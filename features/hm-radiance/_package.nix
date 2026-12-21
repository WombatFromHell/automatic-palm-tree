# hm-radiance's engine package: the pinned radiance tree (tack pin `radiance`, codeberg tag) built
# against TheRock's ROCm 10.2 SDK (tack pin `therock-nixos`). No pin flake is imported, so the whole
# derivation stands on this repo's pins, the way hm-strata's does. A repo-side change would go through
# `tack patch add radiance <file>`; none is needed today, so the pin's tree is used raw.
#
# bin/radiance     the server: one process, one port, models named in a YAML config
# share/radiance   kernels/architectures/quantizers .rkb and fixtures, at RAD_DEFAULT_HOME (baked
#                   from CMAKE_INSTALL_PREFIX, so no RADIANCE_HOME is needed at run time)
# Skipped deliberately: ffmpeg media decoding (`-DRAD_WITH_FFMPEG=OFF`, the only non-vendored dep and
# unused here), rad-export's python tooling, and the test suite (-DRAD_BUILD_TESTS=OFF). ccache is
# wired like hm-strata's/hm-caldera's: bucket /nix/var/cache/ccache/radiance, warn-only guard.
{
  lib,
  pkgs,
  stdenv,
  tackPins,
  gpuTargets,
  ccacheLib,
}: let
  # The shared TheRock setup: one SDK, flag list and env block for every HIP engine here.
  therockLib = (import ../../lib/therock.nix {inherit lib;}) {inherit pkgs tackPins gpuTargets;};

  # Spelled out even where cmake defaults agree, so a flipped default shows up as a change here. ';'
  # is a cmake list separator and a bash command separator, so the target list stays quoted.
  commonDefs = builtins.concatStringsSep " " [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DRAD_GPU_TARGETS='${builtins.concatStringsSep ";" gpuTargets}'"
    "-DRAD_BUILD_TESTS=OFF"
    "-DRAD_WITH_FFMPEG=OFF"
  ];

  engines = stdenv.mkDerivation (finalAttrs: {
    pname = "radiance";
    version = tackPins._meta.radiance.version; # the pin's tag, not a restated literal
    src = tackPins.radiance; # the pinned tree as-is; vendored deps only, no FetchContent fetch

    # gcc's "format" hardening makes -Wformat-security an error, and arch/inkling2 hands a runtime
    # string to a printf-style helper; upstream builds with clang, which does not. Demote that one
    # check for the whole engine: NIX_CXXFLAGS_COMPILE is inert here (the wrapper never reads it).
    hardeningDisable = ["format"];

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.ccache
      pkgs.patchelf
    ];

    env = therockLib.hipEnv // ccacheLib.env "radiance";

    # The tree's own CMakeLists.txt is the entry point; stdenv's configure would guess wrong.
    dontUseCmakeConfigure = true;

    # RAD_HIP_RPATH defaults ON, so bin/radiance carries <sdk>/lib on its RUNPATH (measured: nothing
    # unresolved under a loader trace); installPhase rewrites those entries to the core prefix
    # below, so the ~3.34 GB compiler wheel and the BLAS/DNN/FFT wheel leave the closure. The prefix
    # is passed at configure because CMAKE_INSTALL_FULL_DATADIR -- hence RAD_DEFAULT_HOME -- is
    # computed there.
    configurePhase = ''
      runHook preConfigure
      ${ccacheLib.cacheDir "radiance"}
      cmake -G Ninja -B build ${commonDefs} ${therockLib.hipFlags} ${ccacheLib.hipLaunchers} -DCMAKE_INSTALL_PREFIX=$out
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      cmake --build build -j $NIX_BUILD_CORES
      ccache -s | tail -n 6 || true
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      DESTDIR= cmake --install build
      # The pin's therockRuntimeRpath rewrite, scoped to this derivation: RPATH entries into the SDK
      # become the core prefix. The binary NEEDs only libamdhip64 + libhsa-runtime64 (both in core);
      # the .rkb kernel packs are precompiled and hiprtc/JIT lives in core's llvm+comgr, so the
      # runtime-only BLAS/DNN/FFT/RCCL libs and the device packs stay out of the closure.
      # ponytail: ceiling -- if a future radiance dlopens rocblas/hipblaslt/device libs at runtime,
      # point `to` back at ${therockLib.rock.runtime}/lib (the S1 state).
      from="${therockLib.rock.sdk}/lib" to="${therockLib.rock.core}/_rocm_sdk_core/lib"
      while IFS= read -r -d "" f; do
        isELF "$f" || continue
        rp=$(patchelf --print-rpath "$f" 2>/dev/null) || continue
        # Replace the exact rpath entry, never a substring: a longer entry sharing the prefix
        # (lib64, libexec) is left alone, and the SDK text grep in installCheck then fails the
        # build loudly rather than the rewrite bending it into a path that does not exist.
        new=""
        IFS=: read -ra entries <<< "$rp"
        for e in "''${entries[@]}"; do
          if [ "$e" = "$from" ]; then e="$to"; fi
          new=''${new:+$new:}$e
        done
        [ "$new" = "$rp" ] || patchelf --set-rpath "$new" "$f"
      done < <(find "$out" -type f -print0)
      # The installed cmake config has no consumer in the repo, and its baked-in SDK path is a text
      # reference: nix scans output text, so keeping it drags the 3.34 GB devel wheel back into the
      # closure even with the rpaths rewritten.
      rm -rf "$out/lib/cmake" "$out/lib64/cmake"
      runHook postInstall
    '';

    doInstallCheck = true;

    # Never execute the server here: it probes the card before parsing options, so even --help fails in
    # a device-less sandbox. Prove ELF and library resolution through the loader trace, and prove the
    # baked home by asserting the kernel packs landed where RAD_DEFAULT_HOME names them.
    installCheckPhase = ''
      runHook preInstallCheck
      if [ "$(head -c 4 "$out/bin/radiance" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
        echo "radiance: not an ELF binary" >&2
        exit 1
      fi
      trace="$(LD_TRACE_LOADED_OBJECTS=1 "$out/bin/radiance" 2>&1)" || true
      if echo "$trace" | grep -q "not found"; then
        echo "radiance: unresolved libraries:" >&2
        echo "$trace" | grep "not found" >&2
        exit 1
      fi
      rp="$(patchelf --print-rpath "$out/bin/radiance")"
      case "$rp" in
        *"${therockLib.rock.core}/_rocm_sdk_core/lib"*) ;;
        *) echo "radiance: rpath lacks the core prefix: $rp" >&2; exit 1 ;;
      esac
      case "$rp" in
        *"${therockLib.rock.sdk}/lib"*) echo "radiance: SDK rpath survived: $rp" >&2; exit 1 ;;
        *"${therockLib.rock.runtime}/lib"*) echo "radiance: runtime rpath survived: $rp" >&2; exit 1 ;;
      esac
      if grep -rq "${therockLib.rock.sdk}" "$out"; then
        echo "radiance: SDK store path baked into output text" >&2
        grep -rl "${therockLib.rock.sdk}" "$out" >&2
        exit 1
      fi
      for f in kernels.rkb kernels_moe.rkb; do
        [ -f "$out/share/radiance/$f" ] || { echo "radiance: share/radiance/$f missing" >&2; exit 1; }
      done
      runHook postInstallCheck
    '';

    meta = {
      description = "Multi-model LLM server for AMD RDNA4 (.rad containers and HF checkpoints)";
      homepage = "https://codeberg.org/StillDeadcode/radiance";
      mainProgram = "radiance";
      license = lib.licenses.asl20;
      sourceProvenance = [lib.sourceTypes.fromSource];
      platforms = lib.platforms.linux;
    };
  });
in
  if gpuTargets == []
  then throw "hm-radiance: gpuTargets must name at least one gfx architecture (HIP is the only backend)"
  # the repo flake's bundle exports under the same name, so a consumer can pass either around.
  else engines // {inherit engines;}
