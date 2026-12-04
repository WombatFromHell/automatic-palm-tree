# 'hm-llama's llama.cpp derivation: nixpkgs' own llama-cpp recipe, with the HIP backend turned on
# for the card this host names, built from the two llama pins rather than nixpkgs' GitHub fetch:
# `llama` is upstream at the RDNA release's base commit, `llama-rdna` is the
# stew675/llama-cpp-rdna-boosts tag v18-81a22ceb7-r416, whose scripts/apply-all.sh cuts the release
# tree onto the base. Bumping it is `tack update llama llama-rdna` -- both frozen, so that is a
# deliberate move.
{
  lib,
  git,
  llama-cpp,
  rocmPackages,
  tackPins,
  gpuTargets,
}:
# An empty list is a build for the wrong card, not a CPU build: HIP is the only backend this
# feature ships.
if gpuTargets == []
then throw "llama: features.llama.gpuTargets must name at least one gfx architecture (RX 9070 is [\"gfx1200\" \"gfx1201\"])"
else
  # GPU_TARGETS is the fork's own knob (ggml/src/ggml-hip/CMakeLists.txt forwards it to
  # CMAKE_HIP_ARCHITECTURES and records the arch list the backend library serves). Each arch is a
  # separate kernel compile -- ~6 min and ~350 MB of device code apiece, and the fork caps the arch
  # count because 8 of them overflows GOTTPOFF -- so the list is the difference between a build
  # that finishes and one that does not. features.llama.gpuTargets is exported as GPU_TARGETS, and
  # rocmGpuTargets keeps nixpkgs' own CMAKE_HIP_ARCHITECTURES in agreement with it.
  (llama-cpp.override {
    rocmSupport = true;
    inherit rocmPackages;
    rocmGpuTargets = gpuTargets;

    # No CPU backend variants: this binary runs on the card, and the variants are minutes of
    # compile plus a backend library per ISA for dispatch on CPUs nothing here infers on.
    cpuArchDynamicDispatch = false;

    # GGML_HIP_RCCL stays off: block 12's hybrid all-reduce needs it only on non-RDNA4 GPUs, and
    # this router runs one card.
  }).overrideAttrs (_final: _prev: {
    src = tackPins.llama;

    # The web UI is not built (upstream's LLAMA_BUILD_UI is OFF and nixpkgs never turns it on), so
    # nodejs and the npm hook are dropped along with nixpkgs' `npm run build` preConfigure. Store
    # names carry the version, hence the prefix match.
    nativeBuildInputs =
      lib.filter
      (d: !lib.hasPrefix "nodejs" (d.name or "") && (d.name or "") != "npm-config-hook")
      _prev.nativeBuildInputs
      ++ [git];

    preConfigure = "";

    # nixpkgs' checkPhase runs llama.cpp's own ctest suite, and two of its tests download a model;
    # the sandbox has no network, so they fail (18m50s in, 2/68 red). Tests are not even built then.
    doCheck = false;

    cmakeFlags =
      # nixpkgs' LLAMA_BUILD_* describe its own source, not this tree; the release's own values
      # are set below.
      lib.filter (f: !lib.hasPrefix "-DLLAMA_BUILD_" (toString f)) _prev.cmakeFlags
      ++ [
        # GPU_TARGETS is the fork's own knob; rocmGpuTargets above already set
        # CMAKE_HIP_ARCHITECTURES to the same list.
        "-DGPU_TARGETS=${lib.concatStringsSep ";" gpuTargets}"

        # The filter above drops nixpkgs' LLAMA_BUILD_* set, so upstream's standalone defaults apply:
        # tests and examples are compiled, and doCheck is off, so those TUs are pure build time. The
        # server is re-stated because the filter removed nixpkgs' TRUE.
        "-DLLAMA_BUILD_TESTS:BOOL=FALSE"
        "-DLLAMA_BUILD_EXAMPLES:BOOL=FALSE"
        "-DLLAMA_BUILD_SERVER:BOOL=TRUE"
        # nixpkgs only passes GGML_BACKEND_DL alongside the CPU variants we drop, and the fork's
        # per-arch backend library design needs it: one libggml-hip-<arch>.so, loaded only for the
        # arches the probe sees.
        "-DGGML_BACKEND_DL:BOOL=TRUE"
        (lib.cmakeFeature "GGML_BACKEND_DIR" "${placeholder "out"}/bin")

        # From .devops/rdna-rocm.Dockerfile: RDNA4 device code overflows the PC32/GOTTPOFF models
        # without these, which is why the fork's own images always pass them.
        (lib.cmakeFeature "CMAKE_HIP_FLAGS" "-mcmodel=large -ftls-model=initial-exec")

        # The fork's flash-attention quant cache default is nine pairs; each pair is its own kernel
        # The fork's flash-attention quant cache default is nine pairs; each pair is its own kernel
        # compile. These three cover the KV types every model on this host runs (q4_0, q8_0) plus the
        # f16 fast path. bf16-bf16 is dropped: no model here sets a bf16 KV cache.
        (lib.cmakeFeature "GGML_CUDA_FA_QUANTS" "q4_0-q4_0;q8_0-q8_0;f16-f16")

        # The tree is upstream at 81a22ceb7 (which is itself version 1.1.0, so nixpkgs' version is
        # right) cut by release v18-81a22ceb7-r416, so `llama-server --version` must say that.
        (lib.cmakeFeature "LLAMA_BUILD_COMMIT" "81a22ceb7")
        (lib.cmakeFeature "LLAMA_BUILD_NUMBER" "416")
      ];

    # The release's own helper does the patching: `git am` per block, one commit each, strict
    # first and a 3-way retry only if the strict apply fails. It needs a git working tree, which
    # the tarball src does not have, so the base is committed first.
    #
    # release.json's own tree check is NOT run here: it needs jq, and GitHub's archive drops three
    # paths that are in the commit's tree, so the applied tree can never equal the recorded one.
    # The gate instead is release.json's per-block sha256 manifest -- every block the helper is
    # about to apply is checked against it before the apply.
    patchPhase = ''
      runHook prePatch
      # apply-all.sh ends with a plain `git log`, which tries to page; the sandbox has no pager.
      export GIT_PAGER=cat

      git init -q .
      git -c user.name=llama.cpp -c user.email=llama.cpp@invalid add -A
      git -c user.name=llama.cpp -c user.email=llama.cpp@invalid commit -q -m "llama.cpp base"

      manifest="${tackPins.llama-rdna}/release.json"
      for p in "${tackPins.llama-rdna}"/patches/00[0-9][0-9]-*.patch \
                "${tackPins.llama-rdna}"/patches/03[0-9][0-9]-*.patch; do
        name="$(basename "$p")"
        want="$(grep -oE "\"$name\": \"[0-9a-f]{64}\"" "$manifest" | cut -d'"' -f4)"
        got="$(sha256sum "$p" | cut -d' ' -f1)"
        [ "$want" = "$got" ] || { echo "llama-rdna: $name is $got, release.json says $want"; exit 1; }
      done

      # No --include-optional: optional blocks are opt-in features cut against this release, and
      # the tree they produce is explicitly not the release tree.
      # Run it through bash, not by exec: the helper's shebang is `#!/usr/bin/env bash`, and the
      # sandbox has no /usr/bin/env.
      bash "${tackPins.llama-rdna}/scripts/apply-all.sh" . "${tackPins.llama-rdna}"

      runHook postPatch
    '';

    # The offline proof this build exists to give: the binary names the release commit it was cut
    # from, and the HIP backend library it loaded is in the output.
    installCheckPhase = ''
      runHook preInstallCheck
      "$out/bin/llama-server" --version | grep -q "81a22ceb7" || {
        echo "llama: build info does not name 81a22ceb7"; exit 1;
      }
      find "$out" -name 'libggml-hip*.so' -print -quit | grep -q . || {
        echo "llama: no HIP backend library in the output"; exit 1;
      }
      runHook postInstallCheck
    '';
  })
