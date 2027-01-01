# nix-unit attributes for hm-pyroclast's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/valinor.nix, the suite reads the writer's own text
# and the units that run it, and asserts the engine package through its .drv rather than realizing a
# HIP build (its --version proof lives in the derivation's installCheck).
#
# A model is a userspace document (~/.config/pyroclast/<name>.json), not an option -- the radiance
# pattern: the name is the llama-swap id, the unit instance and the file stem, so the wrapper and the
# writer resolve it at run time and neither text names a model.
#
# The unit, env, wrapper, fragment and without-router shapes are shared with valinor
# (support.nix's backend harness); what stays here is pyroclast's delta: the HIP env,
# hugepages, the `serve` command prefix, and the engine build checks.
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

  wrapperText = s.textOf "pyroclast-server" routerCfg;
  extraWrapperText = s.textOf "pyroclast-server" extraCfg;
  writerText = s.textOf "pyroclast-router-config" routerCfg;
  engine = s.pkgOf "pyroclast" routerCfg;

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
  testPyroclastServerUnitShape = s.backendUnitTest "pyroclast" routerCfg;

  # The wrapper's required inputs ride in Environment, the radiance RADIANCE_RUN trick: the engine
  # path stays out of the wrapper's text so the suites never realize a HIP build. The model is NOT
  # here -- it is a userspace document the wrapper reads at run time -- and hugepages off means the
  # variable is absent (pyroclast reads it as an on/off hint, absent = off).
  testPyroclastServerEnv = s.backendEnvTest "pyroclast" routerCfg {
    bin = {
      prefix = "PYROCLAST_BIN=";
      expected = "PYROCLAST_BIN=${engine}/bin/pyroclast";
    };
    hip = {
      prefix = "PYROCLAST_HIP=";
      expected = "PYROCLAST_HIP=${therockLib.rock.core}/_rocm_sdk_core/lib/libamdhip64.so";
    };
  } ["PYROCLAST_MODEL=" "PYROCLAST_HUGEPAGES="];

  # hugepages = true sets the hint; the unit still gates it at >= 2 GiB at run time, which is
  # pyroclast's own check, not this module's.
  testPyroclastHugepagesOn = {
    expr = let
      unit = hugepagesCfg.systemd.user.services."pyroclast-server@";
    in
      lib.findFirst (e: lib.hasPrefix "PYROCLAST_HUGEPAGES=" e)
      (throw "no PYROCLAST_HUGEPAGES= in the unit's Environment")
      unit.Service.Environment;
    expected = "PYROCLAST_HUGEPAGES=1";
  };

  # The wrapper's contract: the instance name is the config stem, the document is read at run time,
  # and the serve argv is --model <doc> --port <doc's port, else the configured default> plus
  # extraServeArgs verbatim -- untyped, so the module never has to track upstream's flag surface
  # (sampling defaults, --ctx, --kv and the rest all travel through it).
  testPyroclastWrapperArgv = s.backendWrapperTest "pyroclast" 9934 wrapperText extraWrapperText {
    commandPrefix = lib.hasInfix "--command-arg=serve" wrapperText;
    setup =
      lib.hasInfix "PYROCLAST_BIN:?" wrapperText
      && lib.hasInfix "PYROCLAST_HIP:?" wrapperText;
  };

  # The fragment is rendered at run time from the config dir, named after the feature (which is how
  # hm-llamaswap's inferred allowlist keeps it), and rewritten only when its content changes: a
  # rewrite reloads the router, and a reload stops the model that is serving.
  testPyroclastRouterFragment = s.backendFragmentTest "pyroclast" 9934 writerText;

  # The engine compiles for the named cards against TheRock's SDK, carries the pin's version,
  # and enables the build-time install check (--version returns before touching a device).
  testPyroclastEngineBuild = {
    expr = {
      chips = engine.drvAttrs.PYROCLAST_CHIPS;
      rocm = engine.drvAttrs.PYROCLAST_ROCM;
      version = engine.drvAttrs.version;
      doInstallCheck = engine.drvAttrs.doInstallCheck;
    };
    expected = {
      chips = "gfx1201";
      rocm = "${therockLib.rock.sdk}";
      version = s.pins._meta.pyroclast.version or s.pins._meta.pyroclast.rev;
      doInstallCheck = true;
    };
  };

  # The router is the switch: without it there is no unit, no keeper and no fragment writer.
  testPyroclastWithoutRouterShipsNothingRouted = s.backendWithoutRouterTest "pyroclast" "pyroclast";
  testPyroclastRouterDefaultsOn = s.backendRouterDefaultTest "pyroclast";
  testPyroclastRouterNeedsRouter = s.backendRouterNeedsRouterTest "pyroclast";
}
