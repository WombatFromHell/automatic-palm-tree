{
  lib,
  stdenv,
  tackPins,
  rocmPackages,
  cmake,
  ninja,
  gpuTargets,
}: let
  # The pin lives in .tack/pins.toml and pins.lock.json, frozen by rev, so nothing here discovers a
  # newer Strata. One archive carries everything the three CMake projects and the tuning tables need.
  pin = tackPins._meta.strata;

  # nixpkgs ships ROCm as separate store paths, so the single TheRock root that
  # tools/packaging/build_hip_linux.sh names has to be spelled out per part. `clang` is nixpkgs'
  # merged ROCm toolchain, and `clr` is the ROCM_PATH/HIP_PATH root the HIP runtime expects.
  # Scoped inherit, not `inherit rocmPackages`: the attrset also holds names this derivation takes as
  # its own arguments, and a let-bound inherit would shadow them.
  inherit (rocmPackages) clang clr hipblas hipblaslt rocblas;
  # `rocm-device-libs` is not an identifier, so it is the one name spelled out here.
  deviceLibs = rocmPackages.rocm-device-libs;

  # `gpuTargets` is the whole GPU interface: the code objects the engine and the GPU picture reader
  # are compiled for, and the tuning tables copied beside them.
  archs = builtins.concatStringsSep ";" gpuTargets;

  # ROCm's BLAS packages are used exactly as Hydra built them. Their default `gpuTargets` compiles
  # kernels for every supported architecture and the cached binaries really carry ours -- gfx1200 and
  # gfx1201 ship in lib/rocblas/library and lib/hipblaslt/library -- so overriding them here would
  # drop the substitute and build Tensile locally. Only Strata's own code objects are named.
  hipDefs = [
    "-DCMAKE_HIP_COMPILER=${clang}/bin/clang++"
    "-DCMAKE_HIP_COMPILER_ROCM_ROOT=${clr}"
    "-DCMAKE_PREFIX_PATH='${builtins.concatStringsSep ";" [clr hipblas rocblas hipblaslt]}'"
    "-DCMAKE_HIP_FLAGS='--rocm-path=${clr} --rocm-device-lib-path=${deviceLibs}/amdgcn/bitcode'"
  ];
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

      # The looped LoRA adapter overlay for Qwen3.8-Flash-Next, ported from CUDA to HIP. This patch is
      # the whole engine-side port and applies cleanly to the pinned PolyStrata rev: the kernel, its
      # header, the cmake source/test registration, the shared-expert/prefill/verify wiring, the three
      # CLI flags, and the HIP parity test. shortcut: patches/0002-loop-flags-terminal.patch is not
      # applied -- it teaches the shipped Terminal those three flags, and no run config here names one;
      # apply it the day a config does, or `--loop-adapter` reaches the engine silently dropped.
      # patches/0003-loop-adapter-bf16.patch stores the LoRA A/B weights and the LoRA A-projection scratch
      # as BF16 (FP32 accumulate, FP32 output), halving the repeated weight traffic on the decode path.
      # shortcut: patches/0004-loop-adapter-prefill-off.patch is NOT applied -- it is experimental
      # (STRATA_LOOP_PREFILL=0 skips the loop on prefill, which stops prefill saving the recurrent
      # anchors looped decode reads); validate output quality before adding it to this list.
      patches = [./patches/0001-loop-adapter-engine.patch ./patches/0003-loop-adapter-bf16.patch];

      nativeBuildInputs = [cmake ninja clang deviceLibs];
      buildInputs = [clr hipblas rocblas hipblaslt];

      env = {
        HIP_PLATFORM = "amd";
        HIP_COMPILER = "clang";
        HIP_RUNTIME = "rocclr";
        ROCM_PATH = "${clr}";
        HIP_PATH = "${clr}";
      };

      # Three CMake projects out of one tree -- the engine, the CPU picture reader, the GPU picture
      # reader -- each in its own build dir, so cmake's single-project configure hook is not used.
      dontUseCmakeConfigure = true;

      configurePhase = ''
        runHook preConfigure
        cmake -G Ninja -S engine -B build-engine \
          -DCMAKE_BUILD_TYPE=Release -DSTRATA_ENABLE_HIP=ON -DSTRATA_ENABLE_CUDA=OFF \
          -DSTRATA_BUILD_TESTS=OFF -DSTRATA_PORTABLE=ON \
          "-DCMAKE_HIP_ARCHITECTURES=${archs}" ${builtins.concatStringsSep " " hipDefs}
        cmake -G Ninja -S terminal/tools/vision -B build-vision \
          -DCMAKE_BUILD_TYPE=Release -DSTRATA_VISION_CUDA=OFF -DSTRATA_PORTABLE=ON
        cmake -G Ninja -S terminal/tools/vision -B build-vision-hip \
          -DCMAKE_BUILD_TYPE=Release -DSTRATA_VISION_HIP=ON -DSTRATA_PORTABLE=ON \
          "-DSTRATA_VISION_HIP_ARCHS=${archs}" ${builtins.concatStringsSep " " hipDefs}
        runHook postConfigure
      '';

      buildPhase = ''
        runHook preBuild
        # `strata` is the engine; `strata-device` is the card probe the Terminal looks for beside it (serve/server.py
        # hip_auto_devices), so a build that ships only the engine silently never picks a card of its own.
        cmake --build build-engine --target strata strata-device
        cmake --build build-vision --target strata-vision
        cmake --build build-vision-hip --target strata-vision-hip
        runHook postBuild
      '';

      installPhase = ''
                runHook preInstall
                mkdir -p "$out/bin/tuning"
                cp build-engine/strata-device "$out/bin/strata-device"
                cp build-engine/strata "$out/bin/strata"
                cp build-vision/bin/strata-vision "$out/bin/strata-vision"
                cp build-vision-hip/bin/strata-vision-hip "$out/bin/strata-vision-hip"
                # The Terminal ships with the engine: serve/server.py takes its parent folder as ROOT
                # and puts ROOT/tools and ROOT on sys.path, so the pinned rev is what actually runs.
                cp -R terminal "$out/terminal"

                # The engine reads <dir of the executable>/tuning/<arch>-hipblaslt-<hipBLASLt>.txt, and the version in that name
                # is hipBLASLt's own (1.2.2 is 100202), knowable only from the header the built hipBLASLt ships -- not the ROCm
                # release the nixpkgs package is named after (7.2.3 here). One table per named arch, for exactly this version:
                # a table measured against another hipBLASLt is refused by the engine, so copying it would only add a dead file.
                ver=$(awk '/HIPBLASLT_VERSION_MAJOR/ {m=$3} /HIPBLASLT_VERSION_MINOR/ {n=$3} /HIPBLASLT_VERSION_PATCH/ {p=$3}
                  END {print m*100000+n*100+p}' "${hipblaslt}/include/hipblaslt/hipblaslt-version.h")
                if [ -z "$ver" ] || [ "$ver" -lt 100000 ]; then
                  echo "strata: cannot read the hipBLASLt version from ${hipblaslt}/include/hipblaslt/hipblaslt-version.h" >&2
                  exit 1
                fi
                for arch in ${builtins.concatStringsSep " " gpuTargets}; do
                  table="terminal/tools/hip/$arch-hipblaslt-$ver.txt"
                  if [ -f "$table" ]; then
                    cp "$table" "$out/bin/tuning/"
                  else
                    echo "strata: no hipBLASLt tuning table for $arch at version $ver, plain hipBLAS there" >&2
                  fi
                done
                # The Terminal reads this folder as an engine package: BUILD.json names the family, the architectures it has code
                # for, and the hipBLASLt the tables above were measured against (strata_control/hipblaslt_tuning.py, doctor.py).
                engineVer=$(sed -n 's/^project(strata VERSION \([0-9.]*\).*/\1/p' engine/CMakeLists.txt)
                if [ -z "$engineVer" ]; then engineVer="$version"; fi
                cat > "$out/bin/BUILD.json" <<EOF
        {"source": "prebuilt", "backend": "hip", "version": "$engineVer", "archs": ${builtins.toJSON gpuTargets}, "hipblaslt_version": $ver}
        EOF
                runHook postInstall
      '';

      # Every ROCm library names its own store path in its RUNPATH, so the binaries need no ROCm closure of ours.
      # cmake, ninja and the device libs are compile-time only: an installed binary naming one of them is a build
      # leaked into the closure. The ROCm toolchain is deliberately *not* disallowed: HIP's JIT loads `libLLVM` from
      # `rocm-toolchain` through comgr at runtime, so it is in every ROCm library's RUNPATH, and the device libs reach
      # the closure through it (no engine binary references them itself).
      disallowedReferences = [cmake ninja deviceLibs];

      # The patch's whole observable contract: the three loop flags. `--help` prints usage and exits
      # before any HIP device is opened (generate.cpp:3856), so this runs in the build sandbox, where
      # there is no GPU.
      doInstallCheck = true;
      installCheckPhase = ''
        runHook preInstallCheck
        for flag in --loop-adapter --loop-passes --loop-cd-omega; do
          "$out/bin/strata" --help 2>&1 | grep -q -- "$flag" || {
            echo "strata: $flag is missing from --help, the looped-adapter patch did not reach the build" >&2
            exit 1
          }
        done
        runHook postInstallCheck
      '';

      meta = {
        description = "Strata inference engine with the looped LoRA adapter for Qwen3.8-Flash-Next, built for AMD GPUs through HIP";
        homepage = "https://github.com/simplexai-labs/PolyStrata";

        license = lib.licenses.mit;
        mainProgram = "strata";
      };
    }
