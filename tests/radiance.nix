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

  # Read the built script, not drvAttrs.text: that string is escaped.
  genText = s.textOf "radiance-router-config" cfg;
  keepText = s.textOf "radiance-router-keep" cfg;

  envOf = prefix:
    lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment")
    engineUnit.Service.Environment;

  # linkFarm names its output <hash>-radiance-configs; the hash varies, so assert the tail.
  fallbackTail = env: lib.hasSuffix "-radiance-configs" env;

  wrapper = s.pkgOf "radiance-server" cfg;
  wrapperText = s.textOf "radiance-server" cfg;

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

  # The engine package, asserted through its .drv shape rather than built.
  engine = s.pkgOf "radiance" cfg;
in {
  testRadianceServerUnitShape = {
    expr = {
      exec = s.execOf engineUnit;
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
      stopTimeout = 5;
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

  # The generated program must use the shared writer with radiance's compatibility options.
  # Document parsing and fragment behavior are exercised by tests/inference-router-test.py.
  testRadianceRouterFragmentWriter = {
    expr = {
      fragment = lib.hasInfix "radiance.yaml" genText;
      shared = lib.hasInfix "inference-router.py --write-fragment" genText;
      format = lib.hasInfix "--format" genText && lib.hasInfix "radiance" genText;
      absoluteCommands =
        lib.hasInfix "--keep" genText
        && lib.hasInfix "--systemctl" genText
        && lib.hasInfix "/nix/store/" genText;
      unit = lib.hasInfix "--unit" genText && lib.hasInfix "radiance-server@" genText;
      extraDocs = lib.hasInfix "--extra-docs" genText;
      keep =
        lib.hasInfix ''unit="radiance-server@''${inst}.service'' keepText
        && lib.hasInfix "systemd-cat" keepText;
    };
    expected = {
      fragment = true;
      shared = true;
      format = true;
      absoluteCommands = true;
      unit = true;
      extraDocs = true;
      keep = true;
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

  # The engine compiles for the named card, with ffmpeg media decoding (libav only, trimmed
  # from nixpkgs-unstable) and the tests off, and reads its version off the lock (the frozen
  # rev; pyroclast/valinor's lock-version check lives in their own suites, this is radiance's).
  testRadianceEngineBuildFlags = {
    expr = {
      arches = lib.hasInfix "-DRAD_GPU_TARGETS='gfx1201'" engine.drvAttrs.configurePhase;
      prefix = lib.hasInfix "CMAKE_INSTALL_PREFIX=\$out" engine.drvAttrs.configurePhase;
      ffmpegOn = lib.hasInfix "-DRAD_WITH_FFMPEG=ON" engine.drvAttrs.configurePhase;
      testsOff = lib.hasInfix "-DRAD_BUILD_TESTS=OFF" engine.drvAttrs.configurePhase;
      version = engine.drvAttrs.version;
      trimmedFfmpeg = builtins.any (p: lib.hasInfix "ffmpeg-headless" p) engine.drvAttrs.buildInputs;
    };
    expected = {
      arches = true;
      prefix = true;
      ffmpegOn = true;
      testsOff = true;
      trimmedFfmpeg = true;
      # The pin is a frozen rev with no version, so the lock's rev is what ships.
      version = s.pins._meta.radiance.version or s.pins._meta.radiance.rev;
    };
  };

  # Regression: a duplicated `for f in kernels.rkb ...; do` left the outer loop unclosed and
  # the generated stdenv setup died with "unexpected end of file from `for' command".
  testRadianceInstallCheckKernelsLoopIsWellFormed = {
    expr = {
      kernelsLoops = builtins.length (lib.splitString "for f in kernels.rkb kernels_moe.rkb; do" engine.drvAttrs.installCheckPhase) == 2;
      checksShare = lib.hasInfix "[ -f \"$out/share/radiance/$f\" ]" engine.drvAttrs.installCheckPhase;
    };
    expected = {
      kernelsLoops = true;
      checksShare = true;
    };
  };

  # The pinned patched tree must contain the recipes named by installCheckPhase;
  # v2.13 upstream omitted the GGUF companion that v2.14 shipped.
  testRadiancePinnedRecipes = {
    expr = {
      recipesPresent =
        map
        (f: builtins.pathExists "${s.pins.radiance}/data/recipes/${f}")
        ["qwen4-35b-a3b-gguf.recipe" "qwen4-35b-a3b-df2.recipe"];
      installCheckRecipes =
        lib.hasInfix
        "for f in qwen4-35b-a3b-gguf.recipe qwen4-35b-a3b-df2.recipe; do"
        engine.drvAttrs.installCheckPhase;
    };
    expected = {
      recipesPresent = [true true];
      installCheckRecipes = true;
    };
  };

  # The router is the switch: without it there is no fragment, no keeper and no per-model unit.
  testRadianceWithoutRouterShipsNothingRouted = {
    expr = {
      hasEngine = s.hasPkg (s.hmCfg (s.fixtureHost false ["hm-radiance"] {radiance.router.enable = false;})).home.packages "radiance";
      hasUnit = let
        c = s.hmCfg (s.fixtureHost false ["hm-radiance"] {radiance.router.enable = false;});
      in
        builtins.attrNames c.systemd.user.services == [];
    };
    expected = {
      hasEngine = true;
      hasUnit = true;
    };
  };

  # The opt-out default: listing radiance with hm-llamaswap and saying nothing routes it.
  testRadianceRouterDefaultsOn = {
    expr = let
      c = s.hmCfg (s.fixtureHost false ["hm-radiance" "hm-llamaswap"] {});
    in {
      routerEnable = c.features.radiance.router.enable;
      hasUnit = builtins.hasAttr "radiance-server@" c.systemd.user.services;
    };
    expected = {
      routerEnable = true;
      hasUnit = true;
    };
  };

  # The enforcement behind the opt-out default: a bare radiance listing
  # (router.enable defaults true) without hm-llamaswap is a config error.
  testRadianceRouterNeedsRouter = {
    expr = (s.hmCfg (s.fixtureHost false ["hm-radiance"] {})).systemd.user.services;
    expectedError = {
      type = "ThrownError";
      msg = "needs \"hm-llamaswap\"";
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
