# nix-unit attributes for hm-pyroclast's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/radiance.nix, the suite reads the writer's own text
# and the units that run it, and asserts the engine package through its .drv rather than realizing a
# HIP build (its --version proof lives in the derivation's installCheck).
#
# A model is a userspace document (~/.config/pyroclast/<name>.json), not an option -- the radiance
# pattern: the name is the llama-swap id, the unit instance and the file stem, so the wrapper and the
# writer resolve it at run time and neither text names a model.
let
  s = import ./support.nix;
  inherit (s) lib;

  base = {router.enable = true;};

  routerCfg = s.hmCfg (s.fixtureHost false ["hm-pyroclast" "hm-llamaswap"] {pyroclast = base;});
  hugepagesCfg = s.hmCfg (
    s.fixtureHost false ["hm-pyroclast" "hm-llamaswap"]
    {pyroclast = base // {hugepages = true;};}
  );
  extraCfg = s.hmCfg (
    s.fixtureHost false ["hm-pyroclast" "hm-llamaswap"]
    {pyroclast = base // {extraServeArgs = ["--bind" "0.0.0.0"];};}
  );

  units = routerCfg.systemd.user.services;
  serverUnit = units."pyroclast-server@";
  execOf = unit: builtins.head unit.Service.ExecStart;
  envOf = prefix: c:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    c.systemd.user.services."pyroclast-server@".Service.Environment;
  envHas = prefix: c:
    builtins.any (lib.hasPrefix prefix) c.systemd.user.services."pyroclast-server@".Service.Environment;

  pkgOf = name: c:
    lib.findFirst (p: s.pkgName p == name) (throw "no ${name} package") c.home.packages;
  textOf = name: c: builtins.readFile (lib.getExe (pkgOf name c));

  wrapperText = textOf "pyroclast-server" routerCfg;
  extraWrapperText = textOf "pyroclast-server" extraCfg;
  writerText = textOf "pyroclast-router-config" routerCfg;
  engine = pkgOf "pyroclast" routerCfg;

  # The same TheRock resolution the package performs, recomputed here so the expected env values are
  # literals the test can hold: if the module stops setting one, or anchors it at the wrong root,
  # these go red.
  therockLib = (import ../lib/therock.nix {inherit lib;}) {
    inherit (s) pkgs;
    tackPins = s.pins;
    gpuTargets = ["gfx1201"];
  };
in {
  # The unit is the template mkServerUnit builds: one instance per routed model (%i), bound to the
  # router, no memlock (pyroclast never mlocks -- verified: no mlock anywhere in src).
  testPyroclastServerUnitShape = {
    expr = {
      exec = execOf serverUnit;
      bindsTo = serverUnit.Unit.BindsTo or [];
      memlock = serverUnit.Service.LimitMEMLOCK or null;
      startTimeout = serverUnit.Service.TimeoutStartSec;
      stopTimeout = serverUnit.Service.TimeoutStopSec;
      killMode = serverUnit.Service.KillMode;
    };
    expected = {
      exec = "${lib.getExe (pkgOf "pyroclast-server" routerCfg)} %i";
      bindsTo = ["llama-swap.service"];
      memlock = null;
      startTimeout = 0;
      stopTimeout = 20;
      killMode = "control-group";
    };
  };

  # The wrapper's required inputs ride in Environment, the radiance RADIANCE_RUN trick: the engine
  # path stays out of the wrapper's text so the suites never realize a HIP build. The model is NOT
  # here -- it is a userspace document the wrapper reads at run time -- and hugepages off means the
  # variable is absent (pyroclast reads it as an on/off hint, absent = off).
  testPyroclastServerEnv = {
    expr = {
      bin = envOf "PYROCLAST_BIN=" routerCfg;
      hip = envOf "PYROCLAST_HIP=" routerCfg;
      modelOmitted = !envHas "PYROCLAST_MODEL=" routerCfg;
      hugepagesOmitted = !envHas "PYROCLAST_HUGEPAGES=" routerCfg;
    };
    expected = {
      bin = "PYROCLAST_BIN=${engine}/bin/pyroclast";
      hip = "PYROCLAST_HIP=${therockLib.rock.core}/_rocm_sdk_core/lib/libamdhip64.so";
      modelOmitted = true;
      hugepagesOmitted = true;
    };
  };

  # hugepages = true sets the hint; the unit still gates it at >= 2 GiB at run time, which is
  # pyroclast's own check, not this module's.
  testPyroclastHugepagesOn = {
    expr = envOf "PYROCLAST_HUGEPAGES=" hugepagesCfg;
    expected = "PYROCLAST_HUGEPAGES=1";
  };

  # The wrapper's contract: the instance name is the config stem, the document is read at run time,
  # and the serve argv is --model <doc> --port <doc's port, else the configured default> plus
  # extraServeArgs verbatim -- untyped, so the module never has to track upstream's flag surface
  # (sampling defaults, --ctx, --kv and the rest all travel through it).
  testPyroclastWrapperArgv = {
    expr = {
      readsDoc =
        lib.hasInfix ''"$config_dir/$inst.json"'' wrapperText
        && lib.hasInfix "PYROCLAST_CONFIG_DIR:-$HOME/.config/pyroclast" wrapperText;
      modelFromDoc = lib.hasInfix "jq -er '.model'" wrapperText;
      # The port rule is the writer's, verbatim: a positive int overrides the default, anything
      # else is the default -- so the fragment's proxy and the listener cannot drift.
      portDefault = lib.hasInfix "else 9934 end" wrapperText;
      extrasVerbatim = lib.hasInfix "--bind 0.0.0.0" extraWrapperText;
      noExtrasByDefault = !lib.hasInfix "--bind" wrapperText;
      noBakedModel = !lib.hasInfix "PYROCLAST_MODEL" wrapperText;
      # Per-document engine flags (the serveArgs key home.nix's comment anticipated): read from the
      # doc, guarded to an array, appended verbatim before the global tail.
      serveArgsGuard = lib.hasInfix ".serveArgs" wrapperText && lib.hasInfix "mapfile -t serve_args" wrapperText;
      serveArgsAppended = lib.hasInfix "serve_args[@]" wrapperText;
    };
    expected = {
      readsDoc = true;
      modelFromDoc = true;
      portDefault = true;
      extrasVerbatim = true;
      noExtrasByDefault = true;
      noBakedModel = true;
      serveArgsGuard = true;
      serveArgsAppended = true;
    };
  };

  # The fragment is rendered at run time from the config dir, named after the feature (which is how
  # hm-llamaswap's inferred allowlist keeps it), and rewritten only when its content changes: a
  # rewrite reloads the router, and a reload stops the model that is serving.
  testPyroclastRouterFragment = {
    expr = {
      fileName = lib.hasInfix "pyroclast.yaml" writerText;
      scansDir = lib.hasInfix "*.json" writerText && lib.hasInfix "cfg_dir" writerText;
      keeperBaked = lib.hasInfix "pyroclast-router-keep" writerText;
      stopPattern =
        lib.hasInfix "pyroclast-server@" writerText && lib.hasInfix "--user stop" writerText;
      proxy =
        lib.hasInfix "http://127.0.0.1:" writerText
        && lib.hasInfix "default_port = 9934" writerText;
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

  # The engine compiles for the named cards against the SDK, with pyroclast's own ccache switch on,
  # and proves itself by --version (main.rs returns before parsing options or touching a device).
  testPyroclastEngineBuild = {
    expr = {
      chips = engine.drvAttrs.PYROCLAST_CHIPS;
      rocm = engine.drvAttrs.PYROCLAST_ROCM;
      ccache = engine.drvAttrs.PYROCLAST_CCACHE;
      versionCheck = lib.hasInfix "--version" engine.drvAttrs.installCheckPhase;
    };
    expected = {
      chips = "gfx1201";
      rocm = "${therockLib.rock.sdk}";
      ccache = "1";
      versionCheck = true;
    };
  };

  # The router is the switch: without it there is no unit, no keeper and no fragment writer.
  testPyroclastWithoutRouterShipsNothingRouted = {
    expr = {
      hasEngine =
        s.hasPkg
        (s.hmCfg (s.fixtureHost false ["hm-pyroclast"] {pyroclast = {};})).home.packages
        "pyroclast";
      hasUnit = let
        c = s.hmCfg (s.fixtureHost false ["hm-pyroclast"] {pyroclast = {};});
      in
        builtins.attrNames c.systemd.user.services == [];
    };
    expected = {
      hasEngine = true;
      hasUnit = true;
    };
  };
}
