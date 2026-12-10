# 'hm-strata's engine: both EXL3 engines plus the generic one, built from the pinned UPSTREAM
# Strata base with the exl3-port patch series applied in order, ROCm from nixpkgs, so the sandbox
# fetches nothing. A release build links no ggml at all (engine/cmake/strata_ggml.cmake: the
# vendored third_party tree is a test oracle only), so no ggml pin is an input here. The wrappers
# and BUILD.json ship in B3; this file is the engines + the patched tree they run from.
{
  lib,
  stdenv,
  tackPins,
  rocmPackages,
  cmake,
  ninja,
  git,
  gpuTargets,
}: let
  # The pin lives in .tack/pins.toml and pins.lock.json, frozen by rev: the base of the series.
  # It never moves until the series is regenerated (the patchset README's rule).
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
  # The defs both builds share, the WIP flake's build app's own minus its test targets and its
  # python probe (STRATA_EXL3_PYTHON is read only under STRATA_BUILD_TESTS).
  commonDefs = [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DSTRATA_ENABLE_HIP=ON"
    "-DSTRATA_ENABLE_CUDA=OFF"
    "-DSTRATA_PORTABLE=ON"
    "-DSTRATA_BUILD_EXL3=ON"
    # ';' is a cmake list separator but a bash command separator: quote it or everything after
    # gfx1200 (the HIP flags) is eaten by the shell.
    "-DCMAKE_HIP_ARCHITECTURES='${archs}'"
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
      # The base commit is the version; the series tip rides in meta.
      version = pin.rev;

      srcs = [tackPins.strata];
      sourceRoot = "source";

      nativeBuildInputs = [cmake ninja git clang deviceLibs];
      buildInputs = [clr hipblas rocblas hipblaslt];

      env = {
        HIP_PLATFORM = "amd";
        HIP_COMPILER = "clang";
        HIP_RUNTIME = "rocclr";
        ROCM_PATH = "${clr}";
        HIP_PATH = "${clr}";
      };

      # The exl3-port series, plain `git apply` in order: a later patch's context often exists only
      # after earlier ones land, so one sequential pass under errexit is the honest check -- a patch
      # that fails stops the build and nothing half-applied can reach $out. The repo copy is
      # read-only once built, so no repo/commits are needed.
      patchPhase = ''
        runHook prePatch
        for p in ${./patches}/[0-9]*.patch; do
          git apply "$p" || { echo "strata: series stopped at $p" >&2; exit 1; }
        done
        runHook postPatch
      '';

      # Two CMake projects-configs out of one tree -- the flash geometry and the Qwen4-35B one --
      # each in its own build dir, exactly the WIP flake's build app (cmake -S engine), so the
      # single-project configure hook is not used.
      dontUseCmakeConfigure = true;

      configurePhase = ''
        runHook preConfigure
        cmake -G Ninja -S engine -B build-exl3-hip ${builtins.concatStringsSep " " commonDefs} ${hipFlagString}
        cmake -G Ninja -S engine -B build-qwen4-exl3-hip ${builtins.concatStringsSep " " commonDefs} -DSTRATA_EXL3_QWEN4_35B=ON ${hipFlagString}
        runHook postConfigure
      '';

      buildPhase = ''
        runHook preBuild
        # `strata` is the generic engine, identical from both dirs; it ships once, from the flash
        # dir. strata-exl3 differs per geometry by its compile definition and ships under its own
        # name beside it.
        cmake --build build-exl3-hip --target strata strata-exl3
        cmake --build build-qwen4-exl3-hip --target strata-exl3
        runHook postBuild
      '';

      installPhase = ''
        runHook preInstall
        mkdir -p "$out/bin"
        cp build-exl3-hip/strata "$out/bin/strata"
        cp build-exl3-hip/strata-exl3 "$out/bin/strata-exl3"
        cp build-qwen4-exl3-hip/strata-exl3 "$out/bin/strata-exl3-qwen4"

        # The patched tree ships read-only: the wrappers (B3) and serve run tools/ + terminal/ from
        # it at runtime. The build dirs stay out -- they are gigabytes of objects, not runtime.
        mkdir -p "$out/src"
        for f in *; do
          case "$f" in build-exl3-hip|build-qwen4-exl3-hip) ;; *) cp -R "$f" "$out/src/" ;; esac
        done
        runHook postInstall
      '';

      # The offline proof, in a sandbox with no GPU. Each engine's --help prints usage before any
      # device is opened, so a run of it only proves the loader resolved the libraries -- a library
      # the binary cannot find dies in the dynamic linker (exit 127) and prints nothing. The src
      # tree checks prove the series landed: serve.cpp is this series' own file (the resident
      # decode loop), absent from the base.
      doInstallCheck = true;
      installCheckPhase = ''
        runHook preInstallCheck
        for e in "$out/bin/strata" "$out/bin/strata-exl3" "$out/bin/strata-exl3-qwen4"; do
          code=0
          "$e" --help >/dev/null 2>&1 || code=$?
          [ "$code" -le 2 ] || { echo "strata: $e --help exited $code, the engine cannot load its libraries" >&2; exit 1; }
          head -c4 "$e" | grep -q ELF
        done
        for f in engine/src/exl3/run/serve.cpp terminal/serve/server.py tools/iq_pack.py; do
          [ -f "$out/src/$f" ] || { echo "strata: the src tree is missing $f (series did not land?)" >&2; exit 1; }
        done
        runHook postInstallCheck
      '';

      meta = {
        description = "Strata inference engines (generic + EXL3 flash + Qwen4-35B-A3B) for RDNA4, built from the pinned upstream base with the exl3-port series";
        homepage = "https://github.com/Niko1221/Strata";
        mainProgram = "strata";
        license = lib.licenses.mit;
        sourceProvenance = [lib.sourceTypes.fromSource];
        platforms = lib.platforms.linux;
      };
    }