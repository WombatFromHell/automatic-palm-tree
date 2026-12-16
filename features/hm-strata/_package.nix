# hm-strata's engine package, all in this file: the pinned Strata tree (tack pin `strata`,
# github:WombatFromHell/Strata ref staging), the two HIP engines compiled against TheRock's ROCm
# 10.2 SDK (tack pin `therock-nixos`), the Terminal runner, and the tree a run config's relative
# profile paths resolve against. No pin flake is imported: the SDK comes from the pin's own lib, so
# the whole derivation stands on this repo's pins. A repo-side change would go through
# `tack patch add strata <file>` (tack vendors it under .tack/patches/ and hands the patched tree
# back under the same pin name); none is needed today, so the pin's tree is used raw.
#
#   bin/strata        Qwen3.8-Flash-Next (STRATA_GEOMETRY flash_next, the cmake default)
#   bin/strata-qwen4  Qwen4-35B-A3B (-DSTRATA_GEOMETRY=q4_lite: 2048 wide, 40 layers, 256 experts)
#   bin/strata-cli    the Terminal, on a nix Python; strata-server.sh invokes it with `serve`
#   src/              terminal/ and tools/ plus the setup entry points, so `data/expert-profile*.bin`
#                     resolves inside the store.  docs/, app/ and engine/ are build input, never read
#                     at run time, so they are not copied.
{
  lib,
  pkgs,
  stdenv,
  tackPins,
  gpuTargets,
}: let
  # ROCm 10.2 named on purpose: README.md measures against system ROCm 7.2.4, and 10.2.0 is the
  # manifest with a hash for gfx1201.  mkTheRock throws when a version or an arch has no hash, so
  # an unsupported card fails at eval rather than in the compiler.
  rock = (import "${tackPins.therock-nixos}/lib" {inherit lib;}).mkTheRock {
    inherit pkgs;
    gfx = gpuTargets;
    version = "10.2.0";
  };

  # TheRock is self-contained: hipcc, headers and the BLAS libs all live under ${rock.sdk}, so no
  # per-package -I flags and one --rocm-path.
  hipFlags = builtins.concatStringsSep " " [
    "-DCMAKE_HIP_COMPILER=${rock.sdk}/lib/llvm/bin/clang++"
    "-DCMAKE_HIP_COMPILER_ROCM_ROOT=${rock.sdk}"
    "-DCMAKE_PREFIX_PATH=${rock.sdk}"
    "-DCMAKE_HIP_FLAGS='--rocm-path=${rock.sdk} --rocm-device-lib-path=${rock.sdk}/lib/llvm/amdgcn/bitcode'"
  ];

  # README.md's measured command, spelled out even where cmake defaults to ON: a flipped default
  # has to show up here as a change, not silently change the binary.  No -DSTRATA_GGML_DIR: ggml is
  # vendored at engine/third_party/strata-ggml, and with tests off plus STRATA_OWN_CPU_QUANT=ON cmake
  # builds no ggml at all, so the sandbox needs no network.  ';' is a cmake list separator but also a
  # bash command separator, so it stays quoted.
  commonDefs = builtins.concatStringsSep " " [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DSTRATA_ENABLE_HIP=ON"
    "-DSTRATA_ENABLE_CUDA=OFF"
    "-DSTRATA_BUILD_TESTS=OFF"
    "-DSTRATA_BUILD_INKLING=ON"
    "-DSTRATA_BUILD_INKLING2=ON"
    "-DSTRATA_NATIVE_EXPERTS=ON"
    "-DSTRATA_OWN_CPU_QUANT=ON"
    "-DSTRATA_AMD_COMMUNITY_TUNING=ON"
    "-DCMAKE_HIP_ARCHITECTURES='${builtins.concatStringsSep ";" gpuTargets}'"
  ];

  # What terminal/strata.py's preflight names (SERVER_PACKAGES): everything `serve` imports.
  python = pkgs.python3.withPackages (ps: [
    ps.jinja2
    ps.pyyaml
    ps.regex
    ps.psutil
    ps.requests
    ps.numpy
    ps.pillow
  ]);
  # One derivation, two compiled geometries, and the tree beside them.  `engines` is exported as an
  # attribute so a consumer can pass the whole thing around, the name the repo flake's bundle uses.
  engines = stdenv.mkDerivation (finalAttrs: {
    pname = "strata";
    version = "unstable";
    src = tackPins.strata; # the pinned tree as-is; only engine/ is read by cmake, no sourceRoot

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.patchelf
      pkgs.ccache
    ];

    env = {
      HIP_PLATFORM = "amd";
      HIP_COMPILER = "clang";
      HIP_RUNTIME = "rocclr";
      ROCM_PATH = "${rock.sdk}";
      HIP_PATH = "${rock.sdk}";
      # A sandbox build can reuse objects only through a directory nix binds into the sandbox
      # (`sandbox-paths`) that the build users can write.  ccache exits 1 when its directory is
      # not usable (measured), so the launcher is added only after a write test below.
      CCACHE_DIR = "/nix/var/cache/ccache/strata"; # the bucket name follows pname, not the old pin name
      # Written by every nixbld user, so keep objects group-readable: at 0644 a second build
      # user can read a hit but not write into the same bucket.
      CCACHE_UMASK = "007";
      # stdenv's cc-wrapper forwards -frandom-seed=<output hash>, which changes with every
      # derivation hash; without this a rebuild of the same source misses every object.
      CCACHE_SLOPPINESS = "random_seed";
      # ~350 HIP-ish translation units: compress the objects and cap the shared directory.
      CCACHE_COMPRESS = "1";
      CCACHE_MAXSIZE = "4Gi";
    };

    # cmake -S engine is the fork's own entry point; stdenv's own configure would guess wrong.
    dontUseCmakeConfigure = true;

    configurePhase = ''
      runHook preConfigure
      cache=""
      if command -v ccache >/dev/null 2>&1 && mkdir -p "$CCACHE_DIR" 2>/dev/null && [ -w "$CCACHE_DIR" ]; then
        # The HIP translation units go through CMAKE_HIP_COMPILER_LAUNCHER; the C++ one alone
        # would leave the device code uncached.
        cache="-DCMAKE_CXX_COMPILER_LAUNCHER=ccache -DCMAKE_HIP_COMPILER_LAUNCHER=ccache"
      fi
      cmake -G Ninja -S engine -B build-flash ${commonDefs} ${hipFlags} $cache
      cmake -G Ninja -S engine -B build-q4 ${commonDefs} -DSTRATA_GEOMETRY=q4_lite ${hipFlags} $cache
      runHook postConfigure
    '';

    # Only the `strata` target: the HIP branch declares test and bench probe targets at
    # configure, but nothing here builds them.  $NIX_BUILD_CORES is stdenv's own job count.
    buildPhase = ''
      runHook preBuild
      cmake --build build-flash -j $NIX_BUILD_CORES --target strata
      cmake --build build-q4 -j $NIX_BUILD_CORES --target strata
      if [ -n "$cache" ]; then ccache -s | tail -n 6 || true; fi
      runHook postBuild
    '';

    installPhase = ''
              runHook preInstall
              mkdir -p $out/bin
              # strata is the Flash-Next shape; strata-qwen4 is the Qwen4-35B-A3B one. A run config names
              # either by bin/ name and strata-server.sh resolves it beside STRATA_ENGINE.
              install -Dm755 build-flash/strata $out/bin/strata
              install -Dm755 build-q4/strata $out/bin/strata-qwen4

              # A copy, not a symlink: the tree has to live inside this output so a run config's relative
              # profile path resolves against it (strata-server.sh rewrites one to bin/../src).  Only the
              # parts a run reads: terminal/ (the Terminal, its data/ profiles and the hip tuning tables),
              # tools/, and the setup entry points.  The pin's tree is ~232 MB; docs/, app/ and engine/ are
              # most of it and nothing opens them at run time, so copying only these keeps the closure
              # ~48 MB -- the same set the repo's flake bundle ships.
              mkdir -p "$out/src"
              cp -R "$src/terminal" "$src/tools" "$out/src/"
              cp "$src/setup.sh" "$src/START-HERE.bat" "$out/src/"

              # The Qwen4 ranking ships in the tree as terminal/data/qwen4_strp_ranks.bin; setup
              # publishes it into the pack folder as expert-profile-40x256.bin, and writes a uniform
              # 40x256 there when no profile exists.  No code names expert-profile-qwen4-35b.bin, so
              # no profile is generated here.

              # The Terminal entry point. strata.py dispatches to strata_cli, and `serve` starts
              # serve/server.py. The interpreter and the script path are both baked in: `$out` exists only
              # inside a build, so a runtime call would open `/src/terminal/strata.py` and fail.
              cat >"$out/bin/strata-cli" <<EOF
      #!/bin/sh
      exec "${python}/bin/python3" "$out/src/terminal/strata.py" "\$@"
      EOF
              chmod 755 "$out/bin/strata-cli"
              runHook postInstall
    '';

    # Bake TheRock's runtime onto RUNPATH so the engines find libhipblas/rocblas/hipblaslt/amdhip64
    # with no LD_LIBRARY_PATH. The build links against rock.sdk, which records no ROCm rpath, so
    # add it here; installCheck runs after fixup, so its loader trace sees this.
    postFixup = ''
      for bin in strata strata-qwen4; do
        patchelf --add-rpath ${rock.runtime}/lib "$out/bin/$bin"
      done
    '';

    doInstallCheck = true;

    # Never execute the engines here: they probe the card before parsing options, so even --help
    # fails in a device-less sandbox. Prove ELF and library resolution through the loader trace,
    # and prove the Terminal's interpreter by running its serve help (which imports serve.server).
    # STRATA_HIP_WMMA=0 at run time (README.md, Known issues) is the caller's environment, not a
    # build flag, so it is a run config's `env`, not this derivation's.
    installCheckPhase = ''
      runHook preInstallCheck
      for bin in strata strata-qwen4; do
        if [ "$(head -c 4 "$out/bin/$bin" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
          echo "$bin: not an ELF binary" >&2
          exit 1
        fi
        trace="$(LD_TRACE_LOADED_OBJECTS=1 "$out/bin/$bin" 2>&1)" || true
        if echo "$trace" | grep -q "not found"; then
          echo "$bin: unresolved libraries:" >&2
          echo "$trace" | grep "not found" >&2
          exit 1
        fi
      done
      "$out/bin/strata-cli" serve --help >/dev/null
      # The shim must carry the absolute script path: a literal `$out` works inside this build
      # and fails everywhere else.
      grep -q "/nix/store/.*/src/terminal/strata.py" "$out/bin/strata-cli" \
        || { echo "strata-cli: script path is not baked" >&2; exit 1; }
      runHook postInstallCheck
    '';

    meta = {
      description = "Strata inference engines for AMD RDNA4 (Qwen3.8-Flash-Next, Qwen4-35B-A3B)";
      homepage = "https://github.com/WombatFromHell/Strata";
      mainProgram = "strata";
      license = lib.licenses.mit;
      sourceProvenance = [lib.sourceTypes.fromSource];
      platforms = lib.platforms.linux;
    };
  });
in
  if gpuTargets == []
  then throw "hm-strata: gpuTargets must name at least one gfx architecture (HIP is the only backend)"
  # the repo flake's bundle exports under the same name, so a consumer can pass either around.
  else engines // {inherit engines;}
