# nix-unit attributes for hm-polystrata's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/strata.nix, the suite reads the generator's own
# text and the units that run it, and asserts the engine package through its .drv's strings rather
# than realizing the 1.4 GB asset (its loader proof lives in the derivation's installCheck).
# The wrapper's own behaviour (config resolution, exe rewrite, refusal paths) is polystrata-server.sh.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  # hm-llamaswap owns the router unit and the schema; polystrata only contributes a fragment, so
  # the fixture lists both, exactly as a router host does.
  cfg = s.hmCfg (s.fixtureHost false ["hm-polystrata" "hm-llamaswap"] {
    polystrata.router.enable = true;
  });

  units = cfg.systemd.user.services;
  # The router is hm-llamaswap's unit, not polystrata's: it contributes models, owns no listener.
  engineUnit = units."polystrata-server@";
  execOf = unit: builtins.head unit.Service.ExecStart;

  genOf = c:
    lib.findFirst
    (p: s.pkgName p == "polystrata-router-config")
    (throw "no polystrata-router-config program")
    c.home.packages;
  # Read the built script, not drvAttrs.text: that string is escaped.
  genText = builtins.readFile (lib.getExe (genOf cfg));
  paths = cfg.systemd.user.paths;
  refresh = units.polystrata-router-refresh;

  # A model this feature was not given a run config for gets the one it ships in the store.
  nixOnlyCfg = s.hmCfg (s.fixtureHost false ["hm-polystrata" "hm-llamaswap"] {
    polystrata = {
      router.enable = true;
      router.ttl = 60;
      runConfigs.qwen4exp = {
        args = ["--pack" "models/packs/qwen4exp"];
        tokenizer = "/abs/tokenizer";
      };
    };
  });
  # Read out of the unit's own Environment, exactly as the wrapper reads it.
  nixOnlyDir =
    lib.strings.removePrefix "POLYSTRATA_FALLBACK_DIR="
    (lib.findFirst (e: lib.hasPrefix "POLYSTRATA_FALLBACK_DIR=" e) ""
      nixOnlyCfg.systemd.user.services."polystrata-server@".Service.Environment);
  dataDirEnv =
    lib.findFirst (e: lib.hasPrefix "POLYSTRATA_DATA_DIR=" e) ""
    nixOnlyCfg.systemd.user.services."polystrata-server@".Service.Environment;

  wrapper = lib.findFirst (p: s.pkgName p == "polystrata-server") (throw "no polystrata-server wrapper") cfg.home.packages;
  keep = lib.findFirst (p: s.pkgName p == "polystrata-router-keep") (throw "no polystrata-router-keep program") cfg.home.packages;

  # writeShellApplication puts runtimeInputs in the PATH line it generates, so that line is the
  # runtime contract. Store path names carry the pname, not the version, so this does not rot.
  pathLine = lib.findFirst (l: lib.hasPrefix "export PATH=" l) "" (lib.strings.splitString "\n" wrapper.drvAttrs.text);
  # The trailing :$PATH writeShellApplication appends is shell plumbing, not a runtime input.
  pathDirs =
    lib.filter (d: lib.hasPrefix "/nix/store/" d)
    (lib.strings.splitString ":" (builtins.head (lib.match "export PATH=\"(.*)\"" pathLine)));
  # Each PATH entry is a runtime input's bin dir; a store path name is <hash>-<pname>-<version>,
  # so the pname is the second component and this does not rot with the version.
  runtimePnames = map (d: builtins.elemAt (lib.strings.splitString "-" (lib.baseNameOf (lib.strings.removeSuffix "/bin" d))) 1) pathDirs;

  # A router nobody enabled ships no units, no path watcher and no wrapper; the engine still ships.
  offCfg = s.hmCfg (s.fixtureHost false ["hm-polystrata"] {});

  # The engine package: the pinned release asset plus the Terminal tree. Asserted through its .drv
  # strings -- forcing outPath would realize the asset, which no eval-tier test needs.
  enginePkg = lib.findFirst (p: s.pkgName p == "polystrata") (throw "no polystrata engine package") cfg.home.packages;
in {
  # The name is the whole entry: llama-swap id, unit instance and run config file name. cmd and
  # cmdStop are absolute store paths, not PATH names: llama-swap fork/execs them with the PATH it
  # inherited from the unit.
  testPolystrataRoutesTheNameToItsUnitInstance = {
    expr =
      lib.hasInfix "--arg keep /nix/store/" genText
      && lib.hasInfix "--arg stop /nix/store/" genText
      && lib.hasInfix "polystrata-server@" genText
      && lib.hasInfix ".service" genText;
    expected = true;
  };

  # cmd must hold llama-swap's process open for the engine's lifetime, or cmdStop never runs.
  testPolystrataCmdIsAnExecutableThatWaitsOnTheUnit = {
    expr =
      ! lib.hasInfix "&&" genText
      && lib.hasInfix "--arg keep" genText
      && lib.hasInfix "systemctl --user is-active -q" keep.drvAttrs.text;
    expected = true;
  };

  # The proxy is the engine's port, not the router's: clients hit the router, the router hits this.
  # 9933 beside hm-strata's 9932 -- the two features never share a backend port.
  testPolystrataProxyIsTheEnginePort = {
    expr = lib.hasInfix "--arg proxy \"http://127.0.0.1:9933\"" genText;
    expected = true;
  };

  # Idle TTL is the option's value, baked into the generator, so VRAM is released by a config
  # change rather than by editing a YAML nobody wrote.
  testPolystrataIdleTtlIsTheOptionValue = {
    expr =
      lib.hasInfix "--argjson ttl 300" genText
      && lib.hasInfix "--argjson ttl 60" (genOf nixOnlyCfg).drvAttrs.text;
    expected = true;
  };

  # A model is a file, not a Nix entry: the generator globs ~/.config/polystrata at run time
  # (POLYSTRATA_CONFIG_DIR overriding), skips the files that are not models (the Terminal's own
  # monitor reads models.json and shared settings from a config folder), and adds only the names
  # this feature ships in runConfigs. It never reads the Strata project's config dir.
  testPolystrataModelsComeFromTheRunConfigDirs = {
    expr =
      lib.hasInfix "$HOME/.config/polystrata" genText
      && lib.hasInfix "\"$config_dir\"/*.json" genText
      && lib.hasInfix "*.shared-settings.json|models.json" genText
      && lib.hasInfix "names+=()" genText
      && lib.hasInfix "names+=(qwen4exp)" (builtins.readFile (lib.getExe (genOf nixOnlyCfg)))
      && ! lib.hasInfix "$HOME/.config/strata" genText;
    expected = true;
  };

  # The router must report each model's context from the run config's own args (--max-context),
  # and a file that does not parse keeps its name with empty args, so one broken config fails only
  # its own model at load time.
  testPolystrataFragmentDeclaresTheContextCapability = {
    expr =
      lib.hasInfix "--max-context" genText
      && lib.hasInfix "capabilities" genText
      && lib.hasInfix "context:" genText
      && lib.hasInfix "--argjson nixargs" genText
      && lib.hasInfix "--argjson fileargs" genText
      && lib.hasInfix "|| jq -cn" genText;
    expected = true;
  };

  # A new run config is picked up without a rebuild and without restarting llama-swap: the path
  # unit watches the directory (PathModified), not a glob. The fragment lands in the router's
  # shared dir, moved into place rather than written in place, and only when the list changed --
  # a reload unloads the serving model. %t is tmpfs, so the refresh comes back with the router.
  testPolystrataANewRunConfigRegeneratesWithoutARestart = {
    expr =
      paths.polystrata-router-config.Path.PathModified
      == "%h/.config/polystrata"
      && lib.hasInfix "polystrata-router-refresh.service" (toString paths.polystrata-router-config.Path.Unit)
      && refresh.Service.Type == "oneshot"
      && lib.hasInfix "polystrata-router-config" (execOf refresh)
      # Capabilities are excluded from the comparison, so a max-context edit does not reload the
      # router and kill the model that is serving.
      && lib.hasInfix "nocaps" genText
      && lib.hasInfix "/llama-swap" genText
      && lib.hasInfix "polystrata.yaml" genText
      && lib.hasInfix ".polystrata.XXXXXX" genText
      && lib.hasInfix "mv -f" genText
      && refresh.Install.WantedBy == ["llama-swap.service"]
      && refresh.Unit.Before == ["llama-swap.service"];
    expected = true;
  };

  # A model read legitimately needs minutes, so the engine unit must not carry the 90 s default.
  # BindsTo is what frees the VRAM when the router stops: llama-swap does not run cmdStop on
  # SIGTERM (verified against the pinned binary in hm-strata's suite).
  testPolystrataEngineUnitSurvivesASlowLoadAndStopsCleanly = {
    expr =
      engineUnit.Service.TimeoutStartSec
      == 0
      && engineUnit.Service.TimeoutStopSec == 20
      && engineUnit.Service.KillMode == "control-group"
      && engineUnit.Unit.BindsTo == ["llama-swap.service"]
      && engineUnit.Unit.After == ["llama-swap.service"];
    expected = true;
  };

  # The engine and shim are store paths, so they reach the script through Environment, and the
  # instance name is the model. The config dir is not among them: the scripts resolve
  # $HOME/.config/polystrata at run time (POLYSTRATA_CONFIG_DIR overrides), so eval bakes no home
  # path into the unit. The template attr must stay bare (`polystrata-server@`).
  testPolystrataEngineUnitNamesTheStoreEngineAndTheInstance = {
    expr =
      lib.any (e: lib.hasPrefix "POLYSTRATA_ENGINE=" e) engineUnit.Service.Environment
      && ! lib.any (e: lib.hasPrefix "POLYSTRATA_CONFIG_DIR=" e) engineUnit.Service.Environment
      && lib.any (e: lib.hasPrefix "POLYSTRATA_RUN=" e) engineUnit.Service.Environment
      && lib.hasInfix "%i" (execOf engineUnit)
      && units ? "polystrata-server@"
      && ! units ? "polystrata-server@.service";
    expected = true;
  };

  # The fallback config is a file the wrapper can open, carrying the engine's own keys, and the
  # unit names it even for a host that declared no runConfigs.
  testPolystrataRunConfigsShipTheStoreFallbackConfig = {
    expr =
      lib.hasPrefix "/nix/store/" nixOnlyDir
      && builtins.pathExists (nixOnlyDir + "/qwen4exp.json")
      && (builtins.fromJSON (builtins.readFile (nixOnlyDir + "/qwen4exp.json"))).args
      == ["--pack" "models/packs/qwen4exp"]
      && lib.any (e: lib.hasPrefix "POLYSTRATA_FALLBACK_DIR=" e) engineUnit.Service.Environment;
    expected = true;
  };

  # The engine package is the pinned release asset, its loader and RUNPATH patched in place: the
  # strings prove the phases without realizing it. The version comes from the asset url's tag, so
  # a pin bump moves it with no edit here. The loader proof itself (usage line, bundled libs,
  # Terminal imports) is the derivation's installCheck, which runs on every real build.
  testEnginePackageIsThePinnedAssetPatchedForNix = {
    expr =
      lib.hasInfix "polystrata-" enginePkg.drvAttrs.name
      && enginePkg.drvAttrs.version != ""
      && lib.hasInfix "tar xf" enginePkg.drvAttrs.installPhase
      && lib.hasInfix "patchelf --set-interpreter" enginePkg.drvAttrs.fixupPhase
      && lib.hasInfix "--set-rpath" enginePkg.drvAttrs.fixupPhase
      && lib.hasInfix "strata-poly" enginePkg.drvAttrs.installCheckPhase
      && lib.hasInfix "polystrata-cli" enginePkg.drvAttrs.installCheckPhase
      && enginePkg.meta.sourceProvenance == [lib.sourceTypes.binaryNativeCode];
    expected = true;
  };

  # The wrapper ships only with the router on, and its runtime contract is jq: everything else it
  # reads arrives through Environment. writeShellApplication puts runtimeInputs in the PATH line
  # it generates, so that line is the contract.
  testWrapperShipsWithTheRouterAndNeedsOnlyJq = {
    expr =
      lib.elem "jq" runtimePnames
      && ! lib.elem "python3" runtimePnames
      && s.hasPkg cfg.home.packages "polystrata-server"
      # The wrapper's job, asserted on its own text: the store shim is required, and a data/ path
      # is resolved against the tree beside the engine unless the data root holds it.
      && lib.hasInfix "POLYSTRATA_RUN" wrapper.drvAttrs.text
      && lib.hasInfix "(terminal/)?data/" wrapper.drvAttrs.text
      # The data root is created rather than assumed: a default nobody can mkdir is a unit that
      # cannot start, so the default must stay user-creatable.
      && lib.hasInfix ''mkdir -p "$POLYSTRATA_DATA_DIR"'' wrapper.drvAttrs.text
      && lib.hasSuffix "/.local/share/polystrata" dataDirEnv;
    expected = true;
  };

  # A router nobody enabled ships no engine unit, no refresh service and no path watcher -- and no
  # wrapper or keep program -- while the engine itself still ships.
  testRouterDisabledShipsNoUnitsAndNoWrapper = {
    expr =
      (offCfg.systemd.user.services."polystrata-server@" or null)
      == null
      && (offCfg.systemd.user.services.polystrata-router-refresh or null) == null
      && (offCfg.systemd.user.paths.polystrata-router-config or null) == null
      && ! s.hasPkg offCfg.home.packages "polystrata-server"
      && ! s.hasPkg offCfg.home.packages "polystrata-router-keep"
      && s.hasPkg offCfg.home.packages "polystrata";
    expected = true;
  };
}
