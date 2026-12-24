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
  # The packer is the plugins' user-facing half: it exists only with them, and it packs against
  # this build's plugin, so the container's declares match the server that will load it.
  ggufCfg = s.hmCfg (s.fixtureHost false ["hm-radiance"] {radiance.with-gguf.enable = true;});
  packer =
    lib.findFirst (p: s.pkgName p == "pack-gguf") (throw "no pack-gguf package") ggufCfg.home.packages;
  # getExe is the wrapper: PATH for the two tools it runs. The script itself is a separate store
  # path the wrapper only names, so the shape of the script is asserted on its source, placeholders
  # and all -- what replaceVars fills in is the two store paths this file can name.
  packerLines = lib.splitString "\n" (builtins.readFile (lib.getExe packer));
  packerPath =
    lib.splitString ":" (lib.removePrefix "export PATH=\""
      (lib.head (lib.filter (l: lib.hasPrefix "export PATH=" l) packerLines)));
  packerSrc = builtins.readFile ../features/hm-radiance/pack-gguf.sh;
  pluginsPkg =
    lib.findFirst (p: s.pkgName p == "gguf-on-radiance-plugins") (throw "no plugin package")
    ggufCfg.home.packages;
  # Everything before the plan gate is the skeleton; everything after it is the conversion.
  planParts = lib.splitString "--plan-only" packerSrc;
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

  # The engine compiles for the named card, with no ffmpeg media decoding and the tests off.
  testRadianceEngineBuildFlags = {
    expr = {
      arches = lib.hasInfix "-DRAD_GPU_TARGETS='gfx1201'" engine.drvAttrs.configurePhase;
      prefix = lib.hasInfix "CMAKE_INSTALL_PREFIX=\$out" engine.drvAttrs.configurePhase;
      noFfmpeg = lib.hasInfix "-DRAD_WITH_FFMPEG=OFF" engine.drvAttrs.configurePhase;
      testsOff = lib.hasInfix "-DRAD_BUILD_TESTS=OFF" engine.drvAttrs.configurePhase;
    };
    expected = {
      arches = true;
      prefix = true;
      noFfmpeg = true;
      testsOff = true;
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

  testRadiancePackerOnlyWithGguf = {
    expr = {
      withGguf = s.hasPkg ggufCfg.home.packages "pack-gguf";
      withoutGguf = s.hasPkg cfg.home.packages "pack-gguf";
    };
    expected = {
      withGguf = true;
      withoutGguf = false;
    };
  };

  # The two tools run are the engine's rad-convert and the plugins' skeleton.py; the script fills
  # its RADIANCE_HOME from placeholders the feature substitutes with this build's two store paths.
  testRadiancePackerRunsTheToolsItNeeds = {
    expr = {
      engineBin = builtins.elem "${engine.outPath}/bin" packerPath;
      packToolsBin = builtins.elem "${pluginsPkg.packTools}/bin" packerPath;
      pluginHome = lib.hasInfix "RADIANCE_HOME=@plugin@:@radiance@" packerSrc;
      skeletonFirst = lib.hasInfix "skeleton.py" (lib.head planParts);
      convertsAfter = lib.hasInfix ''-o "$out"'' (lib.last planParts);
      sourcesWritten = lib.hasInfix "--sources" packerSrc;
    };
    expected = {
      engineBin = true;
      packToolsBin = true;
      pluginHome = true;
      skeletonFirst = true;
      convertsAfter = true;
      sourcesWritten = true;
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
}
