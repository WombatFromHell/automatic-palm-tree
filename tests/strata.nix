# nix-unit attributes for hm-strata's server/router wiring: what the options become. Nothing is
# built -- the router config is built at run time from the run configs, so the suite reads the
# generator's own text and the units that run it.
# The wrapper's own behaviour (config resolution, exe rewrite, refusal paths) is ./strata-server.bats.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  cfg = s.hmCfg (s.fixtureHost false ["hm-strata"] {
    strata.router.enable = true;
  });

  units = cfg.systemd.user.services;
  router = units.strata-router;
  engineUnit = units."strata-server@";
  # home-manager's systemd options give ExecStart as a one-element list of the argument string.
  execOf = unit: builtins.head unit.Service.ExecStart;

  # The model list is not eval data any more: the generator globs configDir at run time. So the
  # suite asserts on the generator's text -- what it globs and which option values it bakes -- and
  # on the units that run it.
  genOf = c:
    lib.findFirst
    (p: s.pkgName p == "strata-router-config")
    (throw "no strata-router-config program")
    c.home.packages;
  # Read the built script, not drvAttrs.text: that string is escaped, so a quoted shell token in it
  # would have to be asserted as \"...\".
  genText = builtins.readFile (lib.getExe (genOf cfg));
  paths = cfg.systemd.user.paths;
  refresh = units.strata-router-refresh;
  # A model PolyStrata never wrote a run config for gets the one this feature ships in the store.
  nixOnlyCfg = s.hmCfg (s.fixtureHost false ["hm-strata"] {
    strata = {
      router.enable = true;
      router.ttl = 60;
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
  # The name is the whole entry: llama-swap id, unit instance and run config file name. The
  # generator builds that entry from whatever name it found, so cmd and cmdStop are spelled from it.
  testRoutesTheNameToItsUnitInstance = {
    expr =
      lib.hasInfix "strata-router-keep " genText
      && lib.hasInfix "systemctl --user stop strata-server@" genText
      && lib.hasInfix ".service" genText;
    expected = true;
  };

  # cmd must hold llama-swap's process open for the engine's lifetime, or cmdStop never runs.
  # llama-swap fork/execs cmd as program+args, so cmd is the keep script itself and carries no shell
  # syntax; the script is what polls the unit.
  testCmdIsAnExecutableThatWaitsOnTheUnit = {
    expr =
      ! lib.hasInfix "&&" genText
      && lib.hasInfix "strata-router-keep " genText
      && lib.hasInfix "systemctl --user is-active -q" keep.drvAttrs.text;

    expected = true;
  };

  # The proxy is the engine's port, not the router's: clients hit the router, the router hits this.
  testProxyIsTheEnginePort = {
    expr = lib.hasInfix "--arg proxy \"http://127.0.0.1:9932\"" genText;
    expected = true;
  };

  # Idle TTL is the option's value, baked into the generator, so VRAM is released by a config
  # change rather than by editing a YAML nobody wrote.
  testIdleTtlIsTheOptionValue = {
    expr =
      lib.hasInfix "--argjson ttl 300" genText
      && lib.hasInfix "--argjson ttl 60" (genOf nixOnlyCfg).drvAttrs.text;
    expected = true;
  };

  testRouterListensOnItsOwnPortWithItsOwnConfig = {
    expr =
      lib.hasInfix "--listen=127.0.0.1:9931" (execOf router)
      && lib.hasInfix "--config=%t/strata-router.json" (execOf router)
      && lib.hasInfix "--watch-config" (execOf router)
      && lib.hasInfix "strata-router-config" (toString router.Service.ExecStartPre);
    expected = true;
  };

  # A model is a file, not a Nix entry: the generator globs configDir, skips PolyStrata's
  # shared-settings files, and adds only the names this feature ships in runConfigs.
  testModelsComeFromTheRunConfigDirs = {
    expr =
      lib.hasInfix "/.config/polystrata/*.json" genText
      && lib.hasInfix "*.shared-settings.json" genText
      && lib.hasInfix "names+=()" genText
      && lib.hasInfix "names+=(inkling)" (builtins.readFile (lib.getExe (genOf nixOnlyCfg)))
      && ! lib.hasInfix "gyro-s" genText;
    expected = true;
  };

  # A new run config is picked up without a rebuild and without restarting llama-swap: the path
  # The path unit watches the directory (PathModified), not a glob: a glob re-checks after every
  # trigger and fails the unit once the start limit is hit. --watch-config reloads the file it watches.
  testANewRunConfigRegeneratesWithoutARestart = {
    expr =
      paths.strata-router-config.Path.PathModified
      == cfg.features.strata.configDir
      && lib.hasInfix "strata-router-refresh.service" (toString paths.strata-router-config.Path.Unit)
      && refresh.Service.Type == "oneshot"
      && lib.hasInfix "strata-router-config" (execOf refresh)
      # A rewrite only happens when the model list changed: llama-swap unloads the serving model on
      # a reload, so an unchanged list must not touch the file.
      && lib.hasInfix "cmp -s" genText;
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

  # A router nobody enabled ships no units, no path watcher and no llama-swap, and the engine still
  # ships.
  testRouterDisabledShipsNoUnitsAndNoRouter = {
    expr =
      (offCfg.systemd.user.services.strata-router or null)
      == null
      && (offCfg.systemd.user.services."strata-server@" or null) == null
      && (offCfg.systemd.user.paths.strata-router-config or null)
      == null
      && !s.hasPkg offCfg.home.packages "llama-swap"
      && s.hasPkg offCfg.home.packages "strata";
    expected = true;
  };
}
