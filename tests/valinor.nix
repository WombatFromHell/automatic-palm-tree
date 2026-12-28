# nix-unit attributes for hm-valinor's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/pyroclast.nix, the suite reads the writer's own
# text and the units that run it, and asserts the engine package through its .drv rather than
# realizing a HIP build (its loader-trace proof lives in the derivation's installCheck).
#
# A model is a userspace document (~/.config/valinor/<name>.json), not an option -- the radiance
# pattern: the name is the llama-swap id, the unit instance and the file stem, so the wrapper and
# the writer resolve it at run time and neither text names a model.
let
  s = import ./support.nix;
  inherit (s) lib;

  base = {router.enable = true;};

  routerCfg = s.hmCfg (s.fixtureHost false ["hm-valinor" "hm-llamaswap"] {valinor = base;});
  extraCfg = s.hmCfg (
    s.fixtureHost false ["hm-valinor" "hm-llamaswap"]
    {valinor = base // {extraServeArgs = ["--bind" "0.0.0.0"];};}
  );

  units = routerCfg.systemd.user.services;
  serverUnit = units."valinor-server@";
  execOf = unit: builtins.head unit.Service.ExecStart;
  envOf = prefix: c:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    c.systemd.user.services."valinor-server@".Service.Environment;
  envHas = prefix: c:
    builtins.any (lib.hasPrefix prefix) c.systemd.user.services."valinor-server@".Service.Environment;

  pkgOf = name: c:
    lib.findFirst (p: s.pkgName p == name) (throw "no ${name} package") c.home.packages;
  textOf = name: c: builtins.readFile (lib.getExe (pkgOf name c));

  wrapperText = textOf "valinor-server" routerCfg;
  extraWrapperText = textOf "valinor-server" extraCfg;
  writerText = textOf "valinor-router-config" routerCfg;
  engine = pkgOf "valinor" routerCfg;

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
  testValinorServerUnitShape = {
    expr = {
      exec = execOf serverUnit;
      bindsTo = serverUnit.Unit.BindsTo or [];
      memlock = serverUnit.Service.LimitMEMLOCK or null;
      startTimeout = serverUnit.Service.TimeoutStartSec;
      stopTimeout = serverUnit.Service.TimeoutStopSec;
      killMode = serverUnit.Service.KillMode;
    };
    expected = {
      exec = "${lib.getExe (pkgOf "valinor-server" routerCfg)} %i";
      bindsTo = ["llama-swap.service"];
      memlock = null;
      startTimeout = 0;
      stopTimeout = 20;
      killMode = "control-group";
    };
  };

  # The wrapper's required inputs ride in Environment, the radiance RADIANCE_RUN trick: the engine
  # path stays out of the wrapper's text so the suites never realize a HIP build. The model is NOT
  # here -- it is a userspace document the wrapper reads at run time.
  testValinorServerEnv = {
    expr = {
      bin = envOf "VALINOR_BIN=" routerCfg;
      rpath = envOf "VALINOR_RPATH=" routerCfg;
      modelOmitted = !envHas "VALINOR_MODEL=" routerCfg;
    };
    expected = {
      bin = "VALINOR_BIN=${engine}/llama-server";
      rpath =
        "VALINOR_RPATH=${therockLib.rock.runtime}/lib:"
        + "${therockLib.rock.runtime}/lib/llvm/lib:"
        + "${therockLib.rock.core}/_rocm_sdk_core/lib";
      modelOmitted = true;
    };
  };

  # The wrapper's contract: the instance name is the config stem, the document is read at run
  # time, and the serve argv is --model <doc> --port <doc's port, else the configured default>
  # plus extraServeArgs verbatim -- untyped, so the module never has to track upstream's flag
  # surface (sampling defaults, --ctx, --kv and the rest all travel through it).
  testValinorWrapperArgv = {
    expr = {
      sharedApp =
        lib.hasInfix "inference-router.py" wrapperText
        && lib.hasInfix "--config-dir" wrapperText
        && lib.hasInfix "VALINOR_CONFIG_DIR" wrapperText;
      portDefault = lib.hasInfix "--port-default 9938" wrapperText;
      # escapeShellArgs quotes tokens containing '=' (config strings are untrusted).
      extrasVerbatim = lib.hasInfix "'--extra-arg=--bind' '--extra-arg=0.0.0.0'" extraWrapperText;
      noExtrasByDefault = !lib.hasInfix "--extra-arg=" wrapperText;
      noBakedModel = !lib.hasInfix "VALINOR_MODEL" wrapperText;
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
      noIndependentParser =
        !lib.hasInfix "jq" wrapperText
        && !lib.hasInfix "mapfile" wrapperText;
    };
    expected = {
      sharedApp = true;
      portDefault = true;
      extrasVerbatim = true;
      noExtrasByDefault = true;
      noBakedModel = true;
      enginePolicy = true;
      setup = true;
      preExec = true;
      noIndependentParser = true;
    };
  };

  # The fragment is rendered at run time from the config dir, named after the feature (which is
  # how hm-llamaswap's inferred allowlist keeps it), and rewritten only when its content changes:
  # a rewrite reloads the router, and a reload stops the model that is serving.
  testValinorRouterFragment = {
    expr = {
      fileName = lib.hasInfix "valinor.yaml" writerText;
      scansDir = lib.hasInfix "discover_documents" writerText && lib.hasInfix "cfg_dir" writerText;
      keeperBaked = lib.hasInfix "valinor-router-keep" writerText;
      stopPattern =
        lib.hasInfix "valinor-server@" writerText && lib.hasInfix "--user stop" writerText;
      proxy =
        lib.hasInfix "http://127.0.0.1:" writerText
        && lib.hasInfix "default_port = 9938" writerText;
      idempotent = lib.hasInfix "sys.exit(0)" writerText;
    };
    expected = {
      fileName = true;
      scansDir = true;
      keeperBaked = true;
      stopPattern = true;
      proxy = true;
      idempotent = true;
    };
  };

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
  testValinorWithoutRouterShipsNothingRouted = {
    expr = {
      hasEngine =
        s.hasPkg
        (s.hmCfg (s.fixtureHost false ["hm-valinor"] {valinor = {};})).home.packages
        "valinor";
      hasUnit = let
        c = s.hmCfg (s.fixtureHost false ["hm-valinor"] {valinor = {};});
      in
        builtins.attrNames c.systemd.user.services == [];
    };
    expected = {
      hasEngine = true;
      hasUnit = true;
    };
  };
}
