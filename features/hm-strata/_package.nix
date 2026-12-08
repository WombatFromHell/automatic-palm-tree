# 'hm-strata's engine: both EXL3 engines built from the pinned Strata-EXL3-fork rev, the repo's
# patchset applied fail-fast, ROCm from nixpkgs and ggml from its own pin, so the sandbox fetches
# nothing. The three wrappers -- strata-exl3-run and strata-exl3-setup (the fork flake's apps,
# converted) plus strata-exl3-gguf-to-mtp-rt (patch 0006's extractor) -- ship in the same output,
# over the patched tree they run from.
{
  lib,
  stdenv,
  tackPins,
  rocmPackages,
  cmake,
  ninja,
  git,
  zlib,
  pythonEnv,
  gpuTargets,
}: let
  # The pin lives in .tack/pins.toml and pins.lock.json, frozen by rev; it moves only by a
  # deliberate rev edit there plus `tack update strata`, once the whole patchset still applies.
  pin = tackPins._meta.strata;

  # nixpkgs ships ROCm as separate store paths, so the single root the flake's setup.py probe
  # returns has to be spelled out per part. `clang` is nixpkgs' merged ROCm toolchain, and `clr`
  # is the ROCM_PATH/HIP_PATH root the HIP runtime expects.
  inherit (rocmPackages) clang clr hipblas hipblaslt rocblas;
  deviceLibs = rocmPackages.rocm-device-libs;

  # `gpuTargets` is the whole GPU interface: the code objects the engines are compiled for.
  archs = builtins.concatStringsSep ";" gpuTargets;

  # ROCm's BLAS packages stay exactly as Hydra built them: the cached kernels really carry
  # gfx1200/gfx1201 (lib/rocblas/library, lib/hipblaslt/library), so overriding them would build
  # Tensile locally for nothing. Only Strata's own code objects are named.
  hipDefs = [
    "-DCMAKE_HIP_COMPILER=${clang}/bin/clang++"
    "-DCMAKE_HIP_COMPILER_ROCM_ROOT=${clr}"
    "-DCMAKE_PREFIX_PATH='${builtins.concatStringsSep ";" [clr hipblas rocblas hipblaslt]}'"
    "-DCMAKE_HIP_FLAGS='--rocm-path=${clr} --rocm-device-lib-path=${deviceLibs}/amdgcn/bitcode'"
  ];
  # The defs both builds share, the flake's build app's own: ggml comes from its pin instead of
  # the tree's FetchContents clone (a pure build fetches nothing), and PORTABLE keeps ggml from
  # baking the build host's CPU into the binaries.
  commonDefs = [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DSTRATA_ENABLE_HIP=ON"
    "-DSTRATA_ENABLE_CUDA=OFF"
    "-DSTRATA_PORTABLE=ON"
    "-DSTRATA_PREFILL_MMQ=ON"
    # ';' is a cmake list separator but a bash command separator: quote it or everything after
    # gfx1200 (STRATA_GGML_DIR, the HIP flags) is eaten by the shell.
    "-DCMAKE_HIP_ARCHITECTURES='${archs}'"
    "-DSTRATA_GGML_DIR=${tackPins.strata-ggml}"
  ];
  hipFlagString = builtins.concatStringsSep " " hipDefs;
in
  # A build with no architecture named is a build for the wrong card, not a CPU build: HIP is the
  # only backend this feature ships.
  if gpuTargets == []
  then throw "strata: features.strata.gpuTargets must name at least one gfx architecture (RX 9070 is [\"gfx1200\" \"gfx1201\"])"
  else
    stdenv.mkDerivation {
      pname = "strata";
      # The commit is the version; the archive carries no tag to read.
      version = pin.rev;

      srcs = [tackPins.strata];
      sourceRoot = "source";

      # ggml is referenced only as a string (-DSTRATA_GGML_DIR), so listing it here is what puts
      # the pinned tree in the sandbox for cmake's add_subdirectory.
      nativeBuildInputs = [cmake ninja git clang deviceLibs tackPins.strata-ggml];
      buildInputs = [clr hipblas rocblas hipblaslt];

      env = {
        HIP_PLATFORM = "amd";
        HIP_COMPILER = "clang";
        HIP_RUNTIME = "rocclr";
        ROCM_PATH = "${clr}";
        HIP_PATH = "${clr}";
      };

      # The patchset, plain `git apply` (user decision): the repo copy is read-only once built, so
      # no repo/commits are needed. Every patch is checked before any lands -- one bad patch stops
      # the build instead of leaving a half-applied tree.
      patchPhase = ''
        runHook prePatch
        patches="${./patches/0001-nix-apps.patch} ${./patches/0002-chat-template.patch} ${./patches/0003-run-exl3-config-port.patch} ${./patches/0004-launcher-config-passthrough.patch} ${./patches/0005-readme.patch} ${./patches/0006-mtp-gguf-to-rt.patch}"
        for p in $patches; do
          git apply --check "$p"
        done
        for p in $patches; do
          git apply "$p"
        done
        runHook postPatch
      '';

      # Two CMake projects-configs out of one tree -- the generic engine and the Qwen4-35B one --
      # each in its own build dir, exactly the flake's build app, so the single-project configure
      # hook is not used.
      dontUseCmakeConfigure = true;

      configurePhase = ''
        runHook preConfigure
        cmake -G Ninja -S . -B build-hip-exl3 ${builtins.concatStringsSep " " commonDefs} -DSTRATA_BUILD_TESTS=ON ${hipFlagString}
        cmake -G Ninja -S . -B build-qwen4-exl3-hip ${builtins.concatStringsSep " " commonDefs} -DSTRATA_QWEN4_35B=ON ${hipFlagString}
        runHook postConfigure
      '';

      buildPhase = ''
        runHook preBuild
        # `strata` is the engine in both dirs; the Qwen4 dir's binary differs only by its compile
        # definition, so it ships beside the generic one under its own name.
        cmake --build build-hip-exl3 --target strata
        cmake --build build-qwen4-exl3-hip --target strata
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin"
        cp build-hip-exl3/strata "$out/bin/strata"
        cp build-qwen4-exl3-hip/strata "$out/bin/strata-qwen4"

        # The patched tree ships read-only: the wrappers run tools/ and serve/ from it at
        # runtime. The build dirs stay out -- they are gigabytes of objects, not runtime.
        mkdir -p "$out/src"
        for f in *; do
          case "$f" in build-hip-exl3|build-qwen4-exl3-hip) ;; *) cp -R "$f" "$out/src/" ;; esac
        done

        # tools/mtp_gguf_to_exl3_mtp_rt.py reads GGUFs through llama.cpp's gguf-py, which
        # _paths.py looks for at <src>/third_party/llama.cpp/gguf-py. The build dirs (where CMake
        # fetched it) stay out of $out/src, so the pinned tree's copy -- pure Python + numpy, and
        # pythonEnv already carries numpy -- is placed where the tool looks for it.
        mkdir -p "$out/src/third_party/llama.cpp"
        cp -R ${tackPins.strata-ggml}/gguf-py "$out/src/third_party/llama.cpp/gguf-py"

        # server.py reads BUILD.json beside the engine for the version it shows (best-effort, and
        # the tree ships none), so the project's own CMake version is what goes in that file.
        # The project() line carries trailing args (LANGUAGES CXX), so the capture stops at the
        # version and `.*` swallows the rest -- no `)` asserted right after the digits.
        version=$(sed -n 's/^project(strata VERSION \([0-9.]*\).*/\1/p' "$out/src/CMakeLists.txt" | head -1)
        [ -n "$version" ] || { echo "strata: cannot read the project version from CMakeLists.txt" >&2; exit 1; }
        printf '{"version": "%s"}\n' "$version" >"$out/bin/BUILD.json"

        # The flake's two apps, converted: its strata_rocm()/needEnv probes and its .venv python
        # become store paths, and the tree is found beside the script (bin/../src), so nothing is
        # baked at build time. Quoted heredocs: only nix interpolation happens, every shell
        # variable below lands in the script verbatim.
        cat >"$out/bin/strata-exl3-run" <<'STRATA-RUN'
        #!/bin/bash
        set -eu
        export ROCM_PATH="${clr}" HIP_PATH="${clr}"
        export HIP_PLATFORM=amd HIP_COMPILER=clang HIP_RUNTIME=rocclr
        export PATH="${clang}/bin:$PATH"
        export LD_LIBRARY_PATH="${lib.makeLibraryPath [clr hipblas rocblas hipblaslt stdenv.cc.cc.lib zlib]}"
        export STRATA_ROCM_LIB="${lib.makeLibraryPath [clr hipblas rocblas hipblaslt]}"
        root="$(dirname "$(readlink -f "$0")")/.."
        exec ${pythonEnv}/bin/python "$root/src/tools/run_exl3.py" "$@"
        STRATA-RUN

        # One checkpoint's two on-disk pieces, the ones run_exl3.py builds on first launch:
        # tokenizer/ and the bundled EXL3 MTP runtime mtp-rt/. CPU-only tools, so no ROCm env;
        # already-built pieces are reported, not redone.
        cat >"$out/bin/strata-exl3-setup" <<'STRATA-SETUP'
        #!/bin/bash
        set -eu
        if [ "$#" -lt 1 ]; then echo "usage: strata-exl3-setup /path/to/Qwen4-35B-A3B-EXL3-4.5bpw" >&2; exit 1; fi
        dir="$(realpath "$1")"
        if [ ! -f "$dir/config.json" ]; then echo "$dir has no config.json: not a checkpoint" >&2; exit 1; fi
        root="$(dirname "$(readlink -f "$0")")/.."
        py="${pythonEnv}/bin/python"
        if [ -f "$dir/tokenizer/tokenizer.json" ]; then
          echo "tokenizer/ already built: $dir/tokenizer"
        else
          echo "building tokenizer/ from $dir ..."
          "$py" "$root/src/tools/exl3/tokenizer_to_pack.py" --hf "$dir" --out "$dir"
        fi
        if [ -f "$dir/mtp-rt/dense.txt" ]; then
          echo "mtp-rt/ already built: $dir/mtp-rt"
        else
          echo "building mtp-rt/ from the checkpoint's bundled mtp.* tensors ..."
          "$py" "$root/src/tools/exl3/mtp_exl3_to_rt.py" --model-dir "$dir" --out "$dir/mtp-rt"
        fi
        STRATA-SETUP

        # Patch 0006's GGUF -> mtp-rt extractor, same root trick; the refuse-without---force
        # policy is the tool's own, so every flag passes through. CPU-only, no ROCm env.
        cat >"$out/bin/strata-exl3-gguf-to-mtp-rt" <<'STRATA-GGUF'
        #!/bin/bash
        set -eu
        root="$(dirname "$(readlink -f "$0")")/.."
        exec ${pythonEnv}/bin/python "$root/src/tools/mtp_gguf_to_exl3_mtp_rt.py" "$@"
        STRATA-GGUF
        chmod +x "$out/bin/strata-exl3-run" "$out/bin/strata-exl3-setup" "$out/bin/strata-exl3-gguf-to-mtp-rt"
        runHook postInstall
      '';

      # The offline proof, in a sandbox with no GPU. The engines: --help prints usage before any
      # device is opened, so a run of it only proves the loader resolved the libraries -- a library
      # the binary cannot find dies in the dynamic linker (exit 127) and prints nothing. The
      # scripts: they parse, the tree they run from ships, and the patchset demonstrably landed.
      doInstallCheck = true;
      installCheckPhase = ''
        runHook preInstallCheck
        for e in "$out/bin/strata" "$out/bin/strata-qwen4"; do
          code=0
          "$e" --help >/dev/null 2>&1 || code=$?
          [ "$code" -le 2 ] || { echo "strata: $e --help exited $code, the engine cannot load its libraries" >&2; exit 1; }
        done
        head -c4 "$out/bin/strata" | grep -q ELF
        head -c4 "$out/bin/strata-qwen4" | grep -q ELF
        for f in tools/run_exl3.py tools/exl3/tokenizer_to_pack.py tools/exl3/mtp_exl3_to_rt.py tools/mtp_gguf_to_exl3_mtp_rt.py tools/test_mtp_gguf_to_exl3_mtp_rt.py setup.py serve/server.py; do
          [ -f "$out/src/$f" ] || { echo "strata: the src tree is missing $f" >&2; exit 1; }
        done
        # Patch 0003 is the one that gives run_exl3.py its --config reuse path; if it did not
        # land, the tree this ships cannot serve a run config.
        grep -q -- '--config' "$out/src/tools/run_exl3.py" || { echo "strata: patch 0003 did not land" >&2; exit 1; }
        for w in strata-exl3-run strata-exl3-setup strata-exl3-gguf-to-mtp-rt; do bash -n "$out/bin/$w"; done
        grep -q '"version"' "$out/bin/BUILD.json"
        # Patch 0006's extractor ships with its tests: the unit cases are synthetic and run in
        # the sandbox, the three integration cases skip themselves when no MTP GGUF / known-good
        # mtp-rt is on disk. Running them also proves gguf-py resolved inside $out/src, because
        # the test module imports it at load time.
        ${pythonEnv}/bin/python "$out/src/tools/test_mtp_gguf_to_exl3_mtp_rt.py"

        runHook postInstallCheck
      '';

      meta = {
        description = "Strata EXL3 inference engines (generic + Qwen4-35B-A3B) for RDNA4, built from the pinned fork with the repo patchset";
        homepage = "https://github.com/nasone32/Strata-EXL3-fork";
        mainProgram = "strata";
        license = lib.licenses.mit;
        sourceProvenance = [lib.sourceTypes.fromSource];
        platforms = lib.platforms.linux;
      };
    }
