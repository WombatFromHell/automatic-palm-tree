# The gguf-on-radiance plugins (qwen4exp_gguf / q4g_kernels / ggufimport) built against the SAME
# pinned radiance tree ./_package.nix builds the engine from (tack pin `radiance`), so the plugin
# ABI matches the engine this feature ships, whatever the pin says. Opt in via
# features.radiance.with-gguf.enable (./home.nix); needs the tack pin `gguf-on-radiance`.
#
# The engine's `dev` output carries the ABI headers and the cmake config the plugins' find_package
# needs (that half installs straight into $dev, so the engine's $out never holds the SDK paths the
# config records). rad_add_plugin links only radiance::abi (header-only) + amdhip64, so $dev is
# build-time only. Same ccache bucket as the engine ("radiance"): the second compile is cached.
#
# Output: $out/radiance_home/{kernels,architectures,quantizers}/*.so -- point a server run's
# RAD_HOME at it (runtime wiring is the host's job, not baked here).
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
    pname = "gguf-on-radiance-plugins";
    # packTools: the repo's pack-side python chain (skeleton -> drafter/gguflib), stdlib only,
    # so a consumer can build a .rad skeleton beside the engine's rad-convert with no clone.
    outputs = ["out" "packTools"];
    # The pin's tag once `gguf-on-radiance` is pinned; the literal is the fork's current tag.
    version = tackPins._meta."gguf-on-radiance".version or "0.1.4";
    # No fileset: the pin is frozen store content, so unrelated edits cannot re-hash it.
    src = tackPins."gguf-on-radiance";

    # python3: skeleton.py generates the quantiser tables at configure time.
    nativeBuildInputs = [pkgs.cmake pkgs.ninja pkgs.ccache pkgs.python3];

    env = therockLib.hipEnv // ccacheLib.env "gguf-on-radiance";

    dontUseCmakeConfigure = true;

    configurePhase = ''
      runHook preConfigure
      ${ccacheLib.cacheDir "gguf-on-radiance"}
      # hipFlags carries its own -DCMAKE_PREFIX_PATH; ours (both prefixes) goes last, last -D wins.
      cmake -G Ninja -B build \
        ${therockLib.hipFlags} ${ccacheLib.hipLaunchers} \
        '-DCMAKE_HIP_FLAGS_RELEASE=-O3 -DNDEBUG -flto-partitions=8' \
        '-DCMAKE_CXX_FLAGS=-DQ4G_I8' '-DCMAKE_HIP_FLAGS=-DQ4G_I8' \
        -DCMAKE_PREFIX_PATH="${therockLib.rock.sdk};${engine.dev}"
      runHook postConfigure
    '';

    buildPhase = ''
      runHook preBuild
      cmake --build build -j $NIX_BUILD_CORES
      runHook postBuild
    '';

    # rad_add_plugin lands plugins in ${RAD_PLUGIN_OUT}/<kind> (default build/radiance_home).
    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -r build/radiance_home $out/radiance_home

      ${therockLib.runtimeRpath}
      # q4g_kernels NEEDs libamdhip64 from the SDK; rewrite that rpath to core so a profile holding
      # these .so files does not carry the whole SDK wheel set (the engine's own hygiene rule).
      therockRpathRewrite "$out/radiance_home"

      mkdir -p "$packTools/bin"
      # skeleton.py imports its siblings by path, so the chain ships whole: drafter/gguflib are the
      # shared modules, tokenizer/vision are the two skeleton.py pulls in beyond them, and mtp_gguf
      # is the third -- the head's rules -- (stdlib only).
      install -m755 tools/skeleton.py tools/drafter.py tools/gguflib.py tools/tokenizer.py tools/vision.py tools/ple_dequant.py tools/check_pack.py tools/mtp_gguf.py "$packTools/bin/"
      patchShebangs "$packTools/bin"
      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      for kind in kernels architectures quantizers; do
        [ -n "$(find "$out/radiance_home/$kind" -name '*.so' -print -quit 2>/dev/null)" ] \
          || { echo "plugins: no .so under radiance_home/$kind" >&2; exit 1; }
      done
      # The pack chain's python half: prove the shebang resolves and the imports load. Bytecode stays
      # out of the output -- the check must not write into what it checks.
      # Both halves of the head have to ship: the skeleton's flag and the module it imports are
      # proven by one --help, since that flag only exists once mtp_gguf imports.
      PYTHONDONTWRITEBYTECODE=1 "$packTools/bin/skeleton.py" --help | grep -q -- --mtp-gguf
      # The empty-weight guard: run with no args, which prints its usage -- that proves the shebang
      # resolved and the script ran, without writing bytecode into the output it checks.
      # Wrapped in a substitution, not a pipeline: the usage path exits non-zero and stdenv builds
      # under pipefail, which would fail the check on a script that behaved correctly.
      echo "$("$packTools/bin/check_pack.py" 2>&1)" | grep -q "PACK.list"

      # The rewrite above must have taken: an SDK rpath here puts the SDK wheels in the profile closure.
      for f in "$out"/radiance_home/*/*.so; do
        case "$(patchelf --print-rpath "$f")" in *"${therockLib.rock.sdk}"*)
          echo "plugins: $f still carries an SDK rpath" >&2; exit 1;; esac
      done
      runHook postInstallCheck
    '';

    meta = {
      description = "qwen4exp_gguf/q4g_kernels/ggufimport plugins for radiance, TheRock ROCm 10.2";
      homepage = "https://github.com/WombatFromHell/gguf-on-radiance";
      platforms = lib.platforms.linux;
    };
  })
