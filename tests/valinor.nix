# nix-unit attributes for hm-valinor's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/pyroclast.nix, the suite reads the writer's own
# text and the units that run it, and asserts the engine package through its .drv rather than
# realizing a HIP build (its loader-trace proof lives in the derivation's installCheck).
#
# A model is a userspace document (~/.config/valinor/<name>.json), not an option -- the radiance
# pattern: the name is the llama-swap id, the unit instance and the file stem, so the wrapper and
# the writer resolve it at run time and neither text names a model.
#
# The unit, env, wrapper, fragment and without-router shapes are shared with pyroclast
# (support.nix's backend harness); what stays here is valinor's delta: the RPATH env, the
# engine-policy/pre-exec wrapper extras, and the engine build checks.
let
  s = import ./support.nix;
  inherit (s) lib;

  base = {router.enable = true;};

  routerCfg = s.hmCfg (s.fixtureHost false ["hm-valinor" "hm-llamaswap"] {valinor = base;});
  extraCfg = s.hmCfg (
    s.fixtureHost false ["hm-valinor" "hm-llamaswap"]
    {valinor = base // {extraServeArgs = ["--bind" "0.0.0.0"];};}
  );

  wrapperText = s.textOf "valinor-server" routerCfg;
  extraWrapperText = s.textOf "valinor-server" extraCfg;
  writerText = s.textOf "valinor-router-config" routerCfg;
  engine = s.pkgOf "valinor" routerCfg;

  # The same TheRock resolution the package performs, recomputed here so the expected env values
  # are literals the test can hold: if the module stops setting one, or anchors it at the wrong
  # root, these go red.
  therockLib = (import ../lib/therock.nix {inherit lib;}) {
    inherit (s) pkgs;
    tackPins = s.pins;
    gpuTargets = ["gfx1201"];
  };
in {
  # The unit is the template mkServerUnit builds: one instance per routed model (%i), bound to the
  # router, no memlock (valinor's mlock is opt-in, it does not ask).
  testValinorServerUnitShape = s.backendUnitTest "valinor" routerCfg;

  # The wrapper's required inputs ride in Environment, the radiance RADIANCE_RUN trick: the engine
  # path stays out of the wrapper's text so the suites never realize a HIP build. The model is NOT
  # here -- it is a userspace document the wrapper reads at run time.
  testValinorServerEnv = s.backendEnvTest "valinor" routerCfg {
    bin = {
      prefix = "VALINOR_BIN=";
      expected = "VALINOR_BIN=${engine}/llama-server";
    };
    rpath = {
      prefix = "VALINOR_RPATH=";
      expected =
        "VALINOR_RPATH=${therockLib.rock.runtime}/lib:"
        + "${therockLib.rock.runtime}/lib/llvm/lib:"
        + "${therockLib.rock.core}/_rocm_sdk_core/lib";
    };
  } ["VALINOR_MODEL="];

  # The wrapper's contract: the instance name is the config stem, the document is read at run
  # time, and the serve argv is --model <doc> --port <doc's port, else the configured default>
  # plus extraServeArgs verbatim -- untyped, so the module never has to track upstream's flag
  # surface (sampling defaults, --ctx, --kv and the rest all travel through it).
  testValinorWrapperArgv = s.backendWrapperTest "valinor" 9938 wrapperText extraWrapperText {
    enginePolicy =
      lib.hasInfix "--engine" wrapperText
      && lib.hasInfix "--engine-dir" wrapperText
      && lib.hasInfix "VALINOR_BIN" wrapperText;
    setup =
      lib.hasInfix "VALINOR_BIN:?" wrapperText
      && lib.hasInfix "VALINOR_RPATH:?" wrapperText;
    preExec =
      lib.hasInfix "--pre-exec" wrapperText
      && lib.hasInfix "LD_LIBRARY_PATH" wrapperText;
  };

  # The fragment is rendered at run time from the config dir, named after the feature (which is
  # how hm-llamaswap's inferred allowlist keeps it), and rewritten only when its content changes:
  # a rewrite reloads the router, and a reload stops the model that is serving.
  testValinorRouterFragment = s.backendFragmentTest "valinor" 9938 writerText;

  # The engine package verifies the checksum, unpacks, patches RUNPATH, and proves itself by
  # loader trace (a device-less sandbox cannot initialize HIP, so --version is not safe).
  testValinorEngineBuild = {
    expr = {
      verifyPhase = lib.hasInfix "verify.sh" engine.drvAttrs.verifyPhase;
      postFixup = lib.hasInfix "patchelf" engine.drvAttrs.postFixup;
      versionCheck = lib.hasInfix "LD_TRACE_LOADED_OBJECTS" engine.drvAttrs.installCheckPhase;
      # The DFlash2 draft vocab the launcher auto-picks for qwen4exp must ship, not just the dir.
      vocabCheck = lib.hasInfix "data/draft-vocab/en-fr.bin" engine.drvAttrs.installCheckPhase;
      # The rpath must be the interpolated TheRock paths, not a bare $runtimeRpath the shell
      # expands to nothing: a let-bound name only reaches the build as ${...} interpolation.
      # Structural, not a store path: the test's own TheRock resolution need not land on the
      # package's rocm-runtime derivation, and nix refuses match() across two store paths.
      rpath = lib.hasInfix "/lib/llvm/lib" engine.drvAttrs.postFixup;
      # postFixup must not re-enter itself: `runHook postFixup` inside the postFixup hook
      # re-evaluates it forever -- fixupPhase already chains the hooks exactly once.
      noSelfHook = !lib.hasInfix "runHook postFixup" engine.drvAttrs.postFixup;
      version = engine.drvAttrs.version;
    };
    expected = {
      verifyPhase = true;
      postFixup = true;
      versionCheck = true;
      vocabCheck = true;
      rpath = true;
      noSelfHook = true;
      # Derived from the pin the way the engine derives it (removePrefix "v" tag), so the test
      # tracks the lock and a version bump does not silently break it.
      version = lib.removePrefix "v" s.pins._meta.valinor.tag;
    };
  };

  # The router is the switch: without it there is no unit, no keeper and no fragment writer.
  testValinorWithoutRouterShipsNothingRouted = s.backendWithoutRouterTest "valinor" "valinor";
}
