# hm-radiance's engine package: the pinned radiance tree (tack pin `radiance`, frozen rev on the
# read-only mirror) built against TheRock's ROCm 10.2 SDK (tack pin `therock-nixos`). No pin flake
# is imported, so the whole derivation stands on this repo's pins, the way hm-strata's does. A
# `tack patch add radiance <file>` vendors patches under `.tack/patches/radiance`;
# `src = tackPins.radiance` below therefore builds the patched pinned tree.
#
# bin/radiance     the server: one process, one port, models named in a YAML config
# bin/radiance     the server: one process, one port, models named in a YAML config
# bin/rad-convert  GGUF/safetensors -> .rad repack (the qwen4 GGUF sets convert and
#                    serve this way, no out-of-tree plugins); recipes ship in
#                    share/radiance/recipes, including the qwen4-35b-a3b gguf/df2 pair.
# share/radiance   kernels/architectures/quantizers .rkb and fixtures, at RAD_DEFAULT_HOME (baked
#                   from CMAKE_INSTALL_PREFIX, so no RADIANCE_HOME is needed at run time)
# Skipped deliberately: ffmpeg media decoding (`-DRAD_WITH_FFMPEG=OFF`, the only non-vendored dep and
# unused here) and the test suite (-DRAD_BUILD_TESTS=OFF). rad-export's python tooling is installed
# by cmake and made runnable below (patched shebang), so the packing tools need no manual rebuild.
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
    # A frozen source fetch on the read-only mirror, so the lock carries a rev and no version.
    version = tackPins._meta.radiance.version or tackPins._meta.radiance.rev;
    src = tackPins.radiance; # the tack-patched pinned tree; vendored deps only, no FetchContent fetch

    outputs = ["out" "dev"];

    # gcc's "format" hardening makes -Wformat-security an error, and arch/inkling2 hands a runtime
    # string to a printf-style helper; upstream builds with clang, which does not. Demote that one
    # check for the whole engine: NIX_CXXFLAGS_COMPILE is inert here (the wrapper never reads it).
    hardeningDisable = ["format"];

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.ccache
      pkgs.patchelf
      pkgs.python3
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
      # The ABI headers and the cmake config install straight into $dev, so $out never holds the SDK
      # paths the config records (closure hygiene) and stdenv has no duplicated tree to split.
      cmake -G Ninja -B build ${commonDefs} ${therockLib.hipFlags} ${ccacheLib.hipLaunchers} -DCMAKE_INSTALL_PREFIX=$out \
        -DCMAKE_INSTALL_INCLUDEDIR=${placeholder "dev"}/include -DCMAKE_INSTALL_LIBDIR=${placeholder "dev"}/lib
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
      ${therockLib.runtimeRpath}
      therockRpathRewrite "$out"

      # The packing tools' python half (rad-export) ships with an `env python3` shebang that cannot
      # resolve on NixOS; point it at the store interpreter so the tool runs from home.packages as-is.
      patchShebangs "$out/bin" "$out/libexec"
      runHook postInstall
    '';

    doInstallCheck = true;

    # Never execute the server here: it probes the card before parsing options, so even --help fails in
    # a device-less sandbox. Prove ELF and library resolution through the loader trace, and prove the
    # baked home by asserting the kernel packs landed where RAD_DEFAULT_HOME names them.
    installCheckPhase = ''
      runHook preInstallCheck

      for f in lib/cmake/radiance/radiance-config.cmake include/radiance/rad_abi.h; do
        [ -f "$dev/$f" ] || { echo "radiance: dev missing $f" >&2; exit 1; }
      done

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
      if [ "$(head -c 4 "$out/bin/rad-convert" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
        echo "radiance: rad-convert is not an ELF binary" >&2; exit 1
      fi
      for f in qwen4-35b-a3b-gguf.recipe qwen4-35b-a3b-df2.recipe; do
        [ -f "$out/share/radiance/recipes/$f" ] || { echo "radiance: share/radiance/recipes/$f missing" >&2; exit 1; }
      done
      runHook postInstallCheck
      # The packing tool's python half: prove the patched shebang resolves and the script runs.
      "$out/bin/rad-export" --help > /dev/null

    '';

    meta = {
      description = "Multi-model LLM server for AMD RDNA4 (.rad containers and HF checkpoints)";
      homepage = "https://git.stilldeadco.de/radiance/radiance-ro";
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
