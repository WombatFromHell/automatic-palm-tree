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
# Media decoding is on (`-DRAD_WITH_FFMPEG=ON`, fail loudly if pkg-config finds no libav*):
# the engine decodes image/video/audio request parts through libavformat/libavcodec/libswscale/
# libswresample (core/mm/media.cpp), so without them every vision-tower request is refused and
# a default `--mm-max-patches` is forced to 0. The libav libraries come from `pkgs.unstable`
# (ffmpeg-headless, trimmed to just those five below); the engine itself stays on the stable set.
# The test suite is still off (-DRAD_BUILD_TESTS=OFF). rad-export's python tooling is installed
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
  # libav only, from nixpkgs-unstable: ffmpeg-headless's headless default drags in ~50 external
  # libs (x264/x265, vpx, opus, libass, vulkan, ...), but radiance decodes through the five
  # libs below with native JPEG/PNG/WebP/H.264/AAC decoders and encodes only PNG/MJPEG.
  # Switching the headless gate off and re-enabling just those five (plus pixelutils, which
  # generic.nix asserts needs avutil) leaves no CLI binaries and no external encoders: dropping
  # libx264 only disables the H.264 round-trip (video-restoration clips), which degrades on
  # h264_roundtrip_available(); vision-tower decode is unaffected. doCheck is off because
  # FATE needs the CLI binaries this build does not produce.
  # The unstable set's stdenv is a newer glibc than the stable one this engine links
  # against, so the libav libs are rebuilt on the stable stdenv (unstable source and
  # build tools only): ffmpeg 9.1 otherwise drags in GLIBC_2.43/2.44 symbols the
  # stable-glibc linker refuses with --no-allow-shlib-undefined.
  ffmpeg = lib.overrideDerivation (pkgs.unstable.ffmpeg-headless.override {
    inherit (pkgs) stdenv;
    withHeadlessDeps = false;
    buildAvcodec = true;
    buildAvformat = true;
    buildAvutil = true;
    buildSwscale = true;
    buildSwresample = true;
    withPixelutils = true;
    withHardcodedTables = true;
    withSafeBitstreamReader = true;
  }) (_: {doCheck = false;});
  # Spelled out even where cmake defaults agree, so a flipped default shows up as a change here. ';'
  # is a cmake list separator and a bash command separator, so the target list stays quoted.
  commonDefs = builtins.concatStringsSep " " [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DRAD_GPU_TARGETS='${builtins.concatStringsSep ";" gpuTargets}'"
    "-DRAD_BUILD_TESTS=OFF"
    "-DRAD_WITH_FFMPEG=ON"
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
      pkgs.pkg-config
      ffmpeg.dev # pkg-config's .pc files for the five libav libs (native: headers, no runtime)
    ];

    # libavformat/libavcodec/libavutil/libswscale/libswresample for RAD_WITH_FFMPEG=ON:
    # the trimmed pkgs.unstable ffmpeg-headless above; pkg-config's wrapper finds its
    # .pc files in nativeBuildInputs (ffmpeg.dev, above).
    # ffmpeg-headless's default output is an empty `out` dir, so stdenv's fixup would
    # never put its lib dir on the RUNPATH and libav* would not resolve at run time:
    # the runtime output goes in buildInputs, the .pc-carrying dev output above.
    buildInputs = [ffmpeg.lib];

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
      # cmake --install drops the build RPATH entry for pkg-config targets, so the
      # libav* libs would not resolve at run time; put the lib dir back on every ELF
      # (fixup's --shrink-rpath keeps it: the needed libav*.so live there).
      while IFS= read -r -d "" f; do
        isELF "$f" || continue
        rp=$(patchelf --print-rpath "$f" 2>/dev/null) || continue
        case ":$rp:" in *":${ffmpeg.lib}/lib:"*) ;; *) patchelf --set-rpath "$rp:${ffmpeg.lib}/lib" "$f" ;; esac
      done < <(find "$out" -type f -print0)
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
