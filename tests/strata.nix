# nix-unit attributes for hm-strata's server/router wiring: what the options become. Nothing is
# built -- the router YAML is a toFile, so it is read back from the store path the unit names.
# The wrapper's own behaviour (config resolution, exe rewrite, refusal paths) is ./strata-server.bats.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  cfg = s.hmCfg (s.fixtureHost false ["hm-strata"] {
    strata.router.enable = true;
    strata.router.models = ["gyro-s"];
  });

  units = cfg.systemd.user.services;
  router = units.strata-router;
  engineUnit = units."strata-server@";
  # home-manager's systemd options give ExecStart as a one-element list of the argument string.
  execOf = unit: builtins.head unit.Service.ExecStart;

  # The YAML path is read out of the unit's own ExecStart rather than rebuilt: the suite checks the
  # file llama-swap is actually given.
  yamlPath = lib.strings.removePrefix "--config=" (lib.findFirst (a: lib.hasPrefix "--config=" a) "" (lib.strings.splitString " " (execOf router)));
  # Read back as data, not text: the file is JSON (nixpkgs' toYAML is toJSON), and the schema puts
  # every entry under `models`.
  routerConf = builtins.fromJSON (builtins.readFile yamlPath);
  model = routerConf.models.gyro-s;
  # A model PolyStrata never wrote a run config for gets the one this feature ships in the store.
  nixOnlyCfg = s.hmCfg (s.fixtureHost false ["hm-strata"] {
    strata = {
      router.enable = true;
      router.models = ["inkling"];
      runConfigs.inkling = {
        args = ["--pack" "models/Strata-data/packs/inkling"];
        tokenizer = "/abs/tokenizer";
      };
    };
  });
  # Read out of the unit's own Environment, exactly as the wrapper reads it.
  nixOnlyDir =
    lib.strings.removePrefix "STRATA_FALLBACK_DIR="
    (lib.findFirst (e: lib.hasPrefix "STRATA_FALLBACK_DIR=" e) ""
      nixOnlyCfg.systemd.user.services."strata-server@".Service.Environment);

  wrapper = lib.findFirst (p: s.pkgName p == "strata-server") (throw "no strata-server wrapper") cfg.home.packages;
  keep = lib.findFirst (p: s.pkgName p == "strata-router-keep") (throw "no strata-router-keep program") cfg.home.packages;

  # writeShellApplication puts runtimeInputs in the PATH line it generates, so that line is the
  # runtime contract. Store path names carry the pname, not the version, so this does not rot.
  pathLine = lib.findFirst (l: lib.hasPrefix "export PATH=" l) "" (lib.strings.splitString "\n" wrapper.drvAttrs.text);
  pathDirs = lib.strings.splitString ":" (builtins.head (lib.match "export PATH=\"(.*)\"" pathLine));
  # Each PATH entry is a runtime input's bin dir; a store path name is <hash>-<pname>-<version>,
  # so the pname is the second component and this does not rot with the version.
  runtimePnames = map (d: builtins.elemAt (lib.strings.splitString "-" (lib.baseNameOf (lib.strings.removeSuffix "/bin" d))) 1) pathDirs;

  # The engine package itself: the Terminal must ship inside its output, because the data root
  # The engine package itself: the Terminal must ship inside its output, because the wrapper points
  # PYTHONPATH and the config's `terminal/` paths at it.
  enginePkg = lib.findFirst (p: s.pkgName p == "strata") (throw "no strata engine package") cfg.home.packages;
  offCfg = s.hmCfg (s.fixtureHost false ["hm-strata"] {});
in {
  # The name is the whole entry: llama-swap id, unit instance and run config file name.
  testRoutesTheNameToItsUnitInstance = {
    expr =
      lib.hasInfix "strata-router-keep gyro-s" model.cmd
      && lib.hasInfix "systemctl --user stop strata-server@gyro-s.service" model.cmdStop;
    expected = true;
  };

  # cmd must hold llama-swap's process open for the engine's lifetime, or cmdStop never runs.
  # llama-swap fork/execs cmd as program+args, so cmd is the keep script itself and carries no shell
  # syntax; the script is what polls the unit.
  testCmdIsAnExecutableThatWaitsOnTheUnit = {
    expr =
      ! lib.hasInfix "&&" model.cmd
      && lib.hasInfix "strata-router-keep gyro-s" model.cmd
      && lib.hasInfix "systemctl --user is-active -q" keep.drvAttrs.text;

    expected = true;
  };

  # The proxy is the engine's port, not the router's: clients hit the router, the router hits this.
  testProxyIsTheEnginePort = {
    expr = model.proxy == "http://127.0.0.1:9932";
    expected = true;
  };

  # Idle TTL is the option's value, so VRAM is released by a config change, not by editing YAML.
  testIdleTtlIsTheOptionValue = {
    expr = model.ttl == 300;
    expected = true;
  };

  testRouterListensOnItsOwnPortWithItsOwnConfig = {
    expr =
      lib.hasInfix "--listen=127.0.0.1:9931" (execOf router)
      && lib.strings.hasSuffix "-strata-router.yaml" yamlPath;
    expected = true;
  };

  # A model read legitimately needs ~15 min, so the engine unit must not carry the 90 s default.
  # TimeoutStopSec + control-group are what make a manual restart actually free the VRAM.
  testEngineUnitSurvivesASlowLoadAndStopsCleanly = {
    expr =
      engineUnit.Service.TimeoutStartSec
      == 0
      && engineUnit.Service.TimeoutStopSec == 20
      && engineUnit.Service.KillMode == "control-group";
    expected = true;
  };

  # The engine binary is a store path, so it reaches the script through Environment, and the
  # instance name is the model: an empty %i would be a run with no config. home-manager's systemd
  # module appends `.service` to the attr name, so the attr must stay bare (`strata-server@`) or
  # systemd is handed a literal `strata-server@.service.service`, which nothing can instantiate.
  testEngineUnitNamesTheStoreEngineAndTheInstance = {
    expr =
      lib.any (e: lib.hasPrefix "STRATA_ENGINE=" e) engineUnit.Service.Environment
      && lib.any (e: lib.hasPrefix "STRATA_CONFIG_DIR=" e) engineUnit.Service.Environment
      && lib.any (e: lib.hasPrefix "STRATA_TERMINAL=" e) engineUnit.Service.Environment
      && lib.hasInfix "%i" (execOf engineUnit)
      && units ? "strata-server@"
      && ! units ? "strata-server@.service";
    expected = true;
  };

  # The fallback config is a file the wrapper can open, carrying PolyStrata's own keys, and the
  # unit names it even for a host that declared no runConfigs.
  testRunConfigsShipTheStoreFallbackConfig = {
    expr =
      lib.hasPrefix "/nix/store/" nixOnlyDir
      && builtins.pathExists (nixOnlyDir + "/inkling.json")
      && (builtins.fromJSON (builtins.readFile (nixOnlyDir + "/inkling.json"))).args
      == ["--pack" "models/Strata-data/packs/inkling"]
      && lib.any (e: lib.hasPrefix "STRATA_FALLBACK_DIR=" e) engineUnit.Service.Environment;
    expected = true;
  };
  # The Terminal ships with the engine, so the rev that runs is the pinned one, not whatever a
  # checkout on disk happens to be there.
  testEngineShipsTheTerminal = {
    expr = lib.hasInfix "cp -R terminal \"$out/terminal\"" enginePkg.drvAttrs.installPhase;
    expected = true;
  };
  # The wrapper runs jq and the Terminal's Python at runtime, so both must be on its PATH.
  testWrapperRuntimePathHasJqAndPython = {
    expr =
      lib.elem "jq" runtimePnames
      && lib.elem "python3" runtimePnames
      && lib.hasInfix "jq -c" wrapper.drvAttrs.text
      && lib.hasInfix "python3 -m serve.server" wrapper.drvAttrs.text;
    expected = true;
  };

  # A router nobody enabled ships no units and no llama-swap, and the engine still ships.
  testRouterDisabledShipsNoUnitsAndNoRouter = {
    expr =
      (offCfg.systemd.user.services.strata-router or null)
      == null
      && (offCfg.systemd.user.services."strata-server@" or null) == null
      && !s.hasPkg offCfg.home.packages "llama-swap"
      && s.hasPkg offCfg.home.packages "strata";
    expected = true;
  };
}
