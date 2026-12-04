# nix-unit attributes for hm-strata's server half and its contribution to the router: what the
# options become. Nothing is built -- the fragment is written at run time from the run configs, so
# the suite reads the generator's own text and the units that run it.
# The wrapper's own behaviour (config resolution, exe rewrite, refusal paths) is ./strata-server.bats.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  # hm-llamaswap owns the router unit and the schema; strata only contributes a fragment, so the
  # fixture lists both, exactly as a router host does.
  cfg = s.hmCfg (s.fixtureHost false ["hm-strata" "hm-llamaswap"] {
    strata.router.enable = true;
  });

  units = cfg.systemd.user.services;
  # The router is hm-llamaswap's unit, not strata's: strata contributes models, it does not own a listener.
  router = units.llama-swap;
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
  nixOnlyCfg = s.hmCfg (s.fixtureHost false ["hm-strata" "hm-llamaswap"] {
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
      # cmd and cmdStop are absolute store paths, not PATH names: llama-swap fork/execs cmd with
      # the PATH it inherited from the unit, and a bare name there would depend on it.
      # The baked jq args carry a store path, not a PATH name: llama-swap fork/execs cmd with the
      # PATH it inherited from the unit, and a bare name there would depend on it. Asserting the
      # literal prefix rather than the path itself keeps the suite store-path-free.
      lib.hasInfix "--arg keep /nix/store/" genText
      && lib.hasInfix "--arg stop /nix/store/" genText
      && lib.hasInfix "strata-server@" genText
      && lib.hasInfix ".service" genText;
    expected = true;
  };

  # cmd must hold llama-swap's process open for the engine's lifetime, or cmdStop never runs.
  # llama-swap fork/execs cmd as program+args, so cmd is the keep script itself and carries no shell
  # syntax; the script is what polls the unit.
  testCmdIsAnExecutableThatWaitsOnTheUnit = {
    expr =
      ! lib.hasInfix "&&" genText
      && lib.hasInfix "--arg keep" genText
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

  # The router unit is hm-llamaswap's: it reads the eval config plus strata's fragment dir, and
  # strata contributes no scalar of its own.
  testRouterListensOnItsOwnPortWithItsOwnConfig = {
    expr =
      lib.hasInfix "-listen=127.0.0.1:9931" (execOf router)
      && lib.hasInfix "-config-dir=%t/llamaswap" (execOf router)
      && lib.hasInfix "-watch-config" (execOf router)
      && lib.hasInfix "mkdir -p %t/llamaswap" (toString router.Service.ExecStartPre);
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
      && lib.hasInfix "cmp -s" genText
      # The fragment lands in the router's shared dir, named so both the watcher and the merge pick
      # it up, and it is moved into place rather than written in place.
      && lib.hasInfix "/llamaswap" genText
      && lib.hasInfix "strata.yaml" genText
      && lib.hasInfix ".strata.XXXXXX" genText
      && lib.hasInfix "mv -f" genText
      # %t is tmpfs, so nothing regenerates the fragment after a reboot: the refresh has to run
      # before llama-swap reads the merge, and it must come back with the router.
      && refresh.Install.WantedBy == ["llama-swap.service"]
      && refresh.Unit.Before == ["llama-swap.service"];
    expected = true;
  };

  # A model read legitimately needs ~15 min, so the engine unit must not carry the 90 s default.
  # TimeoutStopSec + control-group are what make a manual restart actually free the VRAM.
  testEngineUnitSurvivesASlowLoadAndStopsCleanly = {
    expr =
      engineUnit.Service.TimeoutStartSec
      == 0
      && engineUnit.Service.TimeoutStopSec == 20
      && engineUnit.Service.KillMode == "control-group"
      # llama-swap does not run cmdStop on SIGTERM (verified against the pinned binary), so the
      # engine is stopped by the router's own control group, not by a stop command it never calls.
      && engineUnit.Service.PartOf == ["llama-swap.service"];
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
      && (offCfg.systemd.user.services.llama-swap or null) == null
      && (offCfg.systemd.user.services."strata-server@" or null) == null
      && (offCfg.systemd.user.paths.strata-router-config or null)
      == null
      && offCfg.systemd.user.services."strata-server@".Service.PartOf
      or null
      == null
      && !s.hasPkg offCfg.home.packages "llama-swap"
      && s.hasPkg offCfg.home.packages "strata";
    expected = true;
  };
}
