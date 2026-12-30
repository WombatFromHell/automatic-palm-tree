# The radiance-exl3 plugins (qwen4exp_exl3 / exl3r4d / exl3ref / exl3_quant) built against the SAME
# pinned radiance tree ./_package.nix builds the engine from (tack pin `radiance`), so the plugin
# ABI matches the engine this feature ships, whatever the pin says. Opt in via
# features.radiance.with-exl3.enable (./home.nix); needs the tack pin `radiance-exl3` (the fork).
#
# The engine's `dev` output carries the ABI headers and the cmake config the plugins' find_package
# needs (that half installs straight into $dev, so the engine's $out never holds the SDK paths the
# config records). Pointing CMAKE_PREFIX_PATH at $dev keeps the plugins' release check
# headers-only-skipped (RADIANCE_VERSION names engine 1.7.0) and leaves the ABI check as the one
# that runs -- another number refuses the build, which is the contract we want. rad_add_plugin
# links only radiance::abi (header-only) + amdhip64, so $dev is build-time only. Own ccache bucket
# ("radiance-exl3"), the same plumbing lib/ccache.nix gives the engine.
#
# Output: $out/home/{kernels,architectures,quantizers}/*.so -- the plugin home radiance-exl3's own
# cmake installs (RAD_PLUGIN_INSTALL_HOME); the server unit puts it ahead of the engine's share
# dir on RADIANCE_HOME when with-exl3 is on. exl3r4d compiles for the gpuTargets only.
{
  lib,
  pkgs,
  stdenv,
  tackPins,
  gpuTargets,
  ccacheLib,
  engine,
}: let
  # The shared TheRock setup: one SDK, flag list and env block for every HIP engine here.
  therockLib = (import ../../lib/therock.nix {inherit lib;}) {inherit pkgs tackPins gpuTargets;};
in
  stdenv.mkDerivation (finalAttrs: {
    pname = "radiance-exl3-plugins";
    # The pin is a frozen rev with no version, so the lock's rev names it (the engine's way).
    version = tackPins._meta."radiance-exl3".version or tackPins._meta."radiance-exl3".rev;
    src = tackPins."radiance-exl3";

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.ccache
      pkgs.patchelf
    ];

    env = therockLib.hipEnv // ccacheLib.env "radiance-exl3";

    dontUseCmakeConfigure = true;

    configurePhase = ''
      runHook preConfigure
      ${ccacheLib.cacheDir "radiance-exl3"}
      # hipFlags carries its own -DCMAKE_PREFIX_PATH; ours (both prefixes) goes last, last -D wins.
      cmake -G Ninja -B build \
        -DCMAKE_BUILD_TYPE=Release \
        ${therockLib.hipFlags} ${ccacheLib.hipLaunchers} \
        -DRAD_GPU_TARGETS='${builtins.concatStringsSep ";" gpuTargets}' \
        -DCMAKE_PREFIX_PATH="${therockLib.rock.sdk};${engine.dev}" \
        -DRAD_PLUGIN_INSTALL_HOME="$out/home"
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      cmake --build build -j $NIX_BUILD_CORES
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      cmake --install build
      ${therockLib.runtimeRpath}
      # exl3r4d NEEDs libamdhip64 from the SDK; rewrite that rpath to core so a profile holding
      # these .so files does not carry the whole SDK wheel set (the engine's own hygiene rule).
      therockRpathRewrite "$out/home"
      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      for f in architectures/qwen4exp_exl3.so kernels/exl3r4d.so kernels/exl3ref.so quantizers/exl3_quant.so; do
        [ -f "$out/home/$f" ] || { echo "exl3 plugins: $out/home/$f missing" >&2; exit 1; }
      done
      # The rewrite above must have taken: an SDK rpath here puts the SDK wheels in the profile closure.
      for f in "$out"/home/*/*.so; do
        case "$(patchelf --print-rpath "$f")" in *"''${therockLib.rock.sdk}"*)
          echo "exl3 plugins: $f still carries an SDK rpath" >&2; exit 1;; esac
      done
      runHook postInstallCheck
    '';

    meta = {
      description = "EXL3 routed-expert plugins (qwen4exp_exl3/exl3r4d/exl3ref/exl3_quant) for radiance, TheRock ROCm 10.2";
      homepage = "https://github.com/WombatFromHell/radiance-exl3";
      platforms = lib.platforms.linux;
    };
  })
