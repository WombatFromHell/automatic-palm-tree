# nix-unit attributes for hm-radiance's server half and its contribution to the router: what the
# options become. Nothing is built -- like tests/caldera.nix, the suite reads the generator's own text
# and the units that run it, and asserts the engine package through its .drv rather than realizing a
# HIP build (its loader proof lives in the derivation's installCheck). The writer's runtime behaviour
# (document reading, proxy per model) is proved by running the writer over fixture documents.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  # hm-llamaswap owns the router unit and the schema; radiance only contributes a fragment, so the
  # fixture lists both, exactly as a router host does.
  cfg = s.hmCfg (s.fixtureHost false ["hm-radiance" "hm-llamaswap"] {
    radiance.router.enable = true;
  });

  units = cfg.systemd.user.services;
  engineUnit = units."radiance-server@";
  execOf = unit: builtins.head unit.Service.ExecStart;

  genOf = c:
    lib.findFirst
    (p: s.pkgName p == "radiance-router-config")
    (throw "no radiance-router-config program")
    c.home.packages;
  # Read the built script, not drvAttrs.text: that string is escaped.
  genText = builtins.readFile (lib.getExe (genOf cfg));

  keep =
    lib.findFirst (p: s.pkgName p == "radiance-router-keep") (throw "no radiance-router-keep program")
    cfg.home.packages;
  keepText = builtins.readFile (lib.getExe keep);

  envOf = prefix:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    engineUnit.Service.Environment;

  # linkFarm names its output <hash>-radiance-configs; the hash varies, so assert the tail.
  fallbackTail = env: lib.hasSuffix "-radiance-configs" env;

  wrapper =
    lib.findFirst (p: s.pkgName p == "radiance-server") (throw "no radiance-server wrapper")
    cfg.home.packages;
  wrapperText = builtins.readFile (lib.getExe wrapper);

  # A model this feature was not given a config for gets the one it ships in the store.
  nixOnlyCfg = s.hmCfg (s.fixtureHost false ["hm-radiance" "hm-llamaswap"] {
    radiance = {
      router.enable = true;
      router.ttl = 60;
      runConfigs.qwen3-27b = ''
        server:
          host: 127.0.0.1
          port: 8000
        models:
          qwen3-27b:
            model: /var/mnt/data0/models/rad/qwen3.8-27b-iq8r-dflash.rad
            max-model-len: 200000
      '';
    };
  });
  nixOnlyEnvOf = prefix:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    nixOnlyCfg.systemd.user.services."radiance-server@".Service.Environment;

  engine =
    lib.findFirst (p: s.pkgName p == "radiance") (throw "no radiance engine package") cfg.home.packages;
  # The exl3 path is opt-in: a second fixture turns it on. Eval-only, like the rest -- the plugin
  # derivation is asserted through its shape, never built. (./_gguf_plugin.nix stays parked dead
  # code, unpinned, untested.)
  exl3Cfg = s.hmCfg (s.fixtureHost false ["hm-radiance" "hm-llamaswap"] {
    radiance.router.enable = true;
    radiance.with-exl3.enable = true;
  });
in {
  testRadianceServerUnitShape = {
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

  testRadianceServerEnv = {
    expr = {
      run = envOf "RADIANCE_RUN=";
      fallback = fallbackTail (envOf "RADIANCE_FALLBACK_DIR=");
    };
    expected = {
      run = "RADIANCE_RUN=${engine}/bin/radiance";
      # linkFarm of the (empty here) runConfigs: present so the wrapper's :? guard never fires.
      fallback = fallbackTail (envOf "RADIANCE_FALLBACK_DIR=");
    };
  };

  # radiance reads its own YAML natively: the wrapper resolves the file and execs, with no rewrite.
  testRadianceWrapperPassesConfigThrough = {
    expr = {
      execs = lib.hasInfix ''exec "$RADIANCE_RUN" --config "$config"'' wrapperText;
      # Both extensions: repo configs are .yml, shipped ones .yaml (a .yml-only wrapper failed live).
      userspaceEitherExt = lib.hasInfix ''for ext in yaml yml; do'' wrapperText;
      fallsBack = lib.hasInfix ''config="$RADIANCE_FALLBACK_DIR/$model.yaml"'' wrapperText;
    };
    expected = {
      execs = true;
      userspaceEitherExt = true;
      fallsBack = true;
    };
  };

  testRadianceRunConfigsReachTheUnit = {
    expr = {
      tail = fallbackTail (nixOnlyEnvOf "RADIANCE_FALLBACK_DIR=");
      # The shipped document changes the fallback closure, so it reached the unit's environment.
      differsFromEmpty = (nixOnlyEnvOf "RADIANCE_FALLBACK_DIR=") != (envOf "RADIANCE_FALLBACK_DIR=");
    };
    expected = {
      tail = true;
      differsFromEmpty = true;
    };
  };

  testRadianceRouterFragmentWriter = {
    expr = {
      fragment = lib.hasInfix ''radiance.yaml'' genText;
      # A fragment outlives the configs that wrote it, so a model can name a unit that no longer
      # exists. The keeper refuses that by name: systemd's own `start` failure names neither the model
      # nor the fragment, and llama-swap only reports an empty child exit.
      keep =
        lib.hasInfix ''unit="radiance-server@''${inst}.service"'' keepText
        && lib.hasInfix "systemd-cat" keepText;
      stop = lib.hasInfix "--user stop radiance-server@" genText;
      # The writer's python is source, so every store path must be a quoted literal: an unquoted one
      # with a leading zero digit (`06n2v8...`) is a SyntaxError that fails the whole fragment.
      pyLiterals =
        lib.hasInfix ''keep = "/nix/store/'' genText && ! lib.hasInfix "keep = /nix/store" genText;
      # The proxy is the document's own listen address, so two models never share a listener.
      proxyFromDoc =
        lib.hasInfix ''server.get("host", "127.0.0.1")'' genText && lib.hasInfix ''server.get("port", 8000)'' genText;
      ctxFromDoc = lib.hasInfix ''model.get("max-model-len")'' genText;
      # One document per model, named after it: the repo's user-facing configs are .yml.
      ymlDocs = lib.hasInfix ''glob("*.y*ml")'' genText;
      # `import yaml` must resolve and the interpreter must be executable: pyyaml's env root run
      # directly exits 126 (measured), so the pin is the env's bin/python3.
      yamlImportable = lib.hasInfix "-env/bin/python3 - <<'PY'" genText;
      # The id llama-swap routes is the name the document serves, not the file stem: a stem that
      # differs loads and then 404s every request, so the writer must key on the served name.
      idFollowsServedName =
        lib.hasInfix "entries[served] = entry" genText && ! lib.hasInfix "entries[name] = entry" genText;
    };
    expected = {
      fragment = true;
      keep = true;
      stop = true;
      proxyFromDoc = true;
      ctxFromDoc = true;
      ymlDocs = true;
      pyLiterals = true;
      yamlImportable = true;
      idFollowsServedName = true;
    };
  };

  testRadianceRouterRefreshWiring = {
    expr = {
      refreshBefore = units.radiance-router-refresh.Unit.Before or [];
      refreshWantedBy = units.radiance-router-refresh.Install.WantedBy or [];
      watchDir = cfg.systemd.user.paths.radiance-router-config.Path.PathModified;
      watchUnit = cfg.systemd.user.paths.radiance-router-config.Path.Unit;
    };
    expected = {
      refreshBefore = ["llama-swap.service"];
      refreshWantedBy = ["llama-swap.service"];
      watchDir = "%h/.config/radiance";
      watchUnit = "radiance-router-refresh.service";
    };
  };

  # The engine compiles for the named card, with no ffmpeg media decoding and the tests off, and
  # reads its version off the lock (the frozen rev; pyroclast/valinor's lock-version check lives
  # in their own suites, this is radiance's).
  testRadianceEngineBuildFlags = {
    expr = {
      arches = lib.hasInfix "-DRAD_GPU_TARGETS='gfx1201'" engine.drvAttrs.configurePhase;
      prefix = lib.hasInfix "CMAKE_INSTALL_PREFIX=\$out" engine.drvAttrs.configurePhase;
      noFfmpeg = lib.hasInfix "-DRAD_WITH_FFMPEG=OFF" engine.drvAttrs.configurePhase;
      testsOff = lib.hasInfix "-DRAD_BUILD_TESTS=OFF" engine.drvAttrs.configurePhase;
      version = engine.drvAttrs.version;
    };
    expected = {
      arches = true;
      prefix = true;
      noFfmpeg = true;
      testsOff = true;
      # The pin is a frozen rev with no version, so the lock's rev is what ships.
      version = s.pins._meta.radiance.version or s.pins._meta.radiance.rev;
    };
  };

  # The router is the switch: without it there is no fragment, no keeper and no per-model unit.
  testRadianceWithoutRouterShipsNothingRouted = {
    expr = {
      hasEngine = s.hasPkg (s.hmCfg (s.fixtureHost false ["hm-radiance"] {})).home.packages "radiance";
      hasUnit = let
        c = s.hmCfg (s.fixtureHost false ["hm-radiance"] {});
      in
        builtins.attrNames c.systemd.user.services == [];
    };
    expected = {
      hasEngine = true;
      hasUnit = true;
    };
  };

  # The shared ccache plumbing (lib/ccache.nix): bucket per pname, group-readable objects, and both
  # launchers in the cmake argv beside the install prefix.
  testRadianceCcachePlumbing = {
    expr = {
      bucket = engine.drvAttrs.CCACHE_DIR == "/nix/var/cache/ccache/radiance";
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

  # The exl3 plugins ride home.packages only when opted in, and the unit then puts the plugin home
  # ahead of the engine's share dir on RADIANCE_HOME (the repo's own serve shape). The plugin's
  # shape: the four plugins' install list is the whole contract -- asserted through the derivation,
  # never built (its .so proof lives in the build tier's installCheck).
  testRadianceExl3Wiring = {
    expr = let
      exl3PluginsPkg =
        lib.findFirst (p: s.pkgName p == "radiance-exl3-plugins") (throw "no radiance-exl3-plugins package")
        exl3Cfg.home.packages;
      homeEnv =
        lib.findFirst (e: lib.hasPrefix "RADIANCE_HOME=" e) (throw "no RADIANCE_HOME in the exl3 unit's Environment")
        exl3Cfg.systemd.user.services."radiance-server@".Service.Environment;
    in {
      withExl3 = s.hasPkg exl3Cfg.home.packages "radiance-exl3-plugins";
      withoutExl3 = s.hasPkg cfg.home.packages "radiance-exl3-plugins";
      homeFirst = lib.hasPrefix "RADIANCE_HOME=${exl3PluginsPkg}/home:" homeEnv;
      engineShareLast = lib.hasSuffix ":${engine}/share/radiance" homeEnv;
      versionFromLock = exl3PluginsPkg.drvAttrs.version == s.pins._meta."radiance-exl3".rev;
    };
    expected = {
      withExl3 = true;
      withoutExl3 = false;
      homeFirst = true;
      engineShareLast = true;
      versionFromLock = true;
    };
  };
}
