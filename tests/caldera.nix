# nix-unit attributes for hm-caldera's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/polystrata.nix, the suite reads the generator's
# own text and the units that run it, and asserts the engine package through its .drv rather than
# realizing a HIP build (its loader proof lives in the derivation's installCheck). The wrapper's
# runtime behaviour (config resolution, refusal paths) is caldera-server.sh.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  # hm-llamaswap owns the router unit and the schema; caldera only contributes a fragment, so the
  # fixture lists both, exactly as a router host does.
  cfg = s.hmCfg (s.fixtureHost false ["hm-caldera" "hm-llamaswap"] {
    caldera.router.enable = true;
  });

  units = cfg.systemd.user.services;
  engineUnit = units."caldera-server@";
  execOf = unit: builtins.head unit.Service.ExecStart;

  genOf = c:
    lib.findFirst
    (p: s.pkgName p == "caldera-router-config")
    (throw "no caldera-router-config program")
    c.home.packages;
  # Read the built script, not drvAttrs.text: that string is escaped.
  genText = builtins.readFile (lib.getExe (genOf cfg));

  # The start-and-stay-alive program is a separate package; its text carries the unit name.
  keep =
    lib.findFirst (p: s.pkgName p == "caldera-router-keep") (throw "no caldera-router-keep program")
    cfg.home.packages;
  keepText = builtins.readFile (lib.getExe keep);

  envOf = prefix:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    engineUnit.Service.Environment;

  # linkFarm names its output <hash>-caldera-run-configs; the hash varies, so assert the tail.
  fallbackTail = env: lib.hasSuffix "-caldera-run-configs" env;

  wrapper =
    lib.findFirst (p: s.pkgName p == "caldera-server") (throw "no caldera-server wrapper")
    cfg.home.packages;
  wrapperText = builtins.readFile (lib.getExe wrapper);

  # A model this feature was not given a run config for gets the one it ships in the store.
  nixOnlyCfg = s.hmCfg (s.fixtureHost false ["hm-caldera" "hm-llamaswap"] {
    caldera = {
      router.enable = true;
      router.ttl = 60;
      runConfigs.qwen4-stq = {
        version = 2;
        models = [
          {
            model = "/var/mnt/data0/strata/models/Qwen4-35B-A3B-STQ-3bpw/model.basalt";
            "max-context" = 262144;
          }
        ];
      };
    };
  });
  nixOnlyUnits = nixOnlyCfg.systemd.user.services;
  nixOnlyEnvOf = prefix:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    nixOnlyUnits."caldera-server@".Service.Environment;

  engine =
    lib.findFirst (p: s.pkgName p == "caldera") (throw "no caldera engine package")
    cfg.home.packages;
in {
  testCalderaServerUnitShape = {
    expr = {
      exec = execOf engineUnit;
      bindsTo = engineUnit.Unit.BindsTo or [];
      memlock = engineUnit.Service.LimitMEMLOCK;
      startTimeout = engineUnit.Service.TimeoutStartSec;
      stopTimeout = engineUnit.Service.TimeoutStopSec;
      killMode = engineUnit.Service.KillMode;
    };
    expected = {
      # %i is the model name: one unit serves every routed model.
      exec = "${lib.getExe wrapper} %i";
      bindsTo = ["llama-swap.service"];
      memlock = "infinity";
      startTimeout = 0;
      stopTimeout = 20;
      killMode = "control-group";
    };
  };

  testCalderaServerEnv = {
    expr = {
      run = envOf "CALDERA_RUN=";
      fallback = fallbackTail (envOf "CALDERA_FALLBACK_DIR=");
      host = envOf "CALDERA_HOST=";
      port = envOf "CALDERA_PORT=";
    };
    expected = {
      run = "CALDERA_RUN=${engine}/bin/caldera-serve";
      # linkFarm of the (empty here) runConfigs: present so the wrapper's :? guard never fires.
      fallback = fallbackTail (envOf "CALDERA_FALLBACK_DIR=");
      host = "CALDERA_HOST=127.0.0.1";
      port = "CALDERA_PORT=9934";
    };
  };

  # caldera reads its own JSON natively: the wrapper resolves the file and execs, with no rewrite.
  testCalderaWrapperPassesConfigThrough = {
    expr = {
      execs = lib.hasInfix ''exec "$CALDERA_RUN" --config "$config" --host "$host" --port "$port"'' wrapperText;
      prefersUserspace = lib.hasInfix ''config="$config_dir/$model.json"'' wrapperText;
      fallsBack = lib.hasInfix ''config="$CALDERA_FALLBACK_DIR/$model.json"'' wrapperText;
      noRewriter = !lib.hasInfix "jq" wrapperText;
    };
    expected = {
      execs = true;
      prefersUserspace = true;
      fallsBack = true;
      noRewriter = true;
    };
  };

  testCalderaRunConfigsReachTheUnit = {
    expr = {
      tail = fallbackTail (nixOnlyEnvOf "CALDERA_FALLBACK_DIR=");
      # The shipped document changes the fallback closure, so it reached the unit's environment.
      differsFromEmpty = (nixOnlyEnvOf "CALDERA_FALLBACK_DIR=") != (envOf "CALDERA_FALLBACK_DIR=");
    };
    expected = {
      tail = true;
      differsFromEmpty = true;
    };
  };

  testCalderaRouterFragmentWriter = {
    expr = {
      fragment = lib.hasInfix ''out="$dir/caldera.yaml"'' genText;
      # A fragment outlives the run configs that wrote it, so a model can name a unit that no longer
      # exists. The keeper refuses that by name: systemd's own `start` failure names neither the model
      # nor the fragment, and llama-swap only reports an empty child exit.
      keep =
        lib.hasInfix ''unit="caldera-server@''${inst}.service"'' keepText
        && lib.hasInfix ''"caldera-router-keep: model ''${inst} did not load: ''${unit}"'' keepText
        # Measured: llama-swap keeps its child's output to itself, so the refusal writes to the
        # journal itself instead of stderr.
        && lib.hasInfix "systemd-cat" keepText;
      stop = lib.hasInfix "--user stop caldera-server@" genText;
      proxy = lib.hasInfix "http://127.0.0.1:9934" genText;
      # The context capability comes from the run config's own max-context, not a flag list.
      ctxFromDoc = lib.hasInfix ''map(."max-context" // 0) | max'' genText;
    };
    expected = {
      fragment = true;
      keep = true;
      stop = true;
      proxy = true;
      ctxFromDoc = true;
    };
  };

  testCalderaRouterRefreshWiring = {
    expr = {
      refreshBefore = units.caldera-router-refresh.Unit.Before or [];
      refreshWantedBy = units.caldera-router-refresh.Install.WantedBy or [];
      watchDir = cfg.systemd.user.paths.caldera-router-config.Path.PathModified;
      watchUnit = cfg.systemd.user.paths.caldera-router-config.Path.Unit;
    };
    expected = {
      refreshBefore = ["llama-swap.service"];
      refreshWantedBy = ["llama-swap.service"];
      watchDir = "%h/.config/caldera";
      watchUnit = "caldera-router-refresh.service";
    };
  };

  # The engine compiles for the named card and only the Qwen4 family, with the flags _package.nix
  # promises (README's AMDGPU_TARGETS is inert; CMAKE_HIP_ARCHITECTURES is what cmake reads).
  testCalderaEngineBuildFlags = {
    expr = {
      backend = lib.hasInfix "-DBASALT_BACKEND=HIP" engine.drvAttrs.configurePhase;
      models = lib.hasInfix "-DBASALT_MODELS=qwen4exp" engine.drvAttrs.configurePhase;
      arches = lib.hasInfix "-DCMAKE_HIP_ARCHITECTURES='gfx1201'" engine.drvAttrs.configurePhase;
      noReadmeFlag = !lib.hasInfix "AMDGPU_TARGETS" engine.drvAttrs.configurePhase;
    };
    expected = {
      backend = true;
      models = true;
      arches = true;
      noReadmeFlag = true;
    };
  };

  # The shared ccache plumbing (lib/ccache.nix), asserted the same way tests/strata.nix asserts it:
  # bucket per pname, group-readable objects, and both launchers in the cmake argv.
  testCalderaCcachePlumbing = {
    expr = {
      bucket = engine.drvAttrs.CCACHE_DIR == "/nix/var/cache/ccache/caldera";
      umask = engine.drvAttrs.CCACHE_UMASK == "007";
      sloppiness = engine.drvAttrs.CCACHE_SLOPPINESS == "random_seed";
      cap = engine.drvAttrs.CCACHE_MAXSIZE == "4Gi";
      hipLauncher = lib.hasInfix "-DCMAKE_HIP_COMPILER_LAUNCHER=ccache" engine.drvAttrs.configurePhase;
    };
    expected = {
      bucket = true;
      umask = true;
      sloppiness = true;
      cap = true;
      hipLauncher = true;
    };
  };
}
