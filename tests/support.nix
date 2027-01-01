# Shared plumbing for the eval-only suites in tests/.
# Nothing here builds: assertions force option values, never derivations.
#
# `builtins.tryEval` cannot gate on errors in this Nix (a deferred error is a
# value, so tryEval reports success), so "this must throw" checks are nix-unit
# attributes carrying `expectedError`, gated on the exit status of tests/suite.nix.
let
  root = ../.;
  # The flake outputs, for the suites that assert on their shape. Its inputs are not read here:
  # `pins` is the input set, the same records lib/default.nix resolves.
  flake = builtins.getFlake (toString root);
  pins = import ../.tack;
  # pins.toml as data, so a suite reads the lock without re-importing the tack dir.
  pinsToml = builtins.fromTOML (builtins.readFile ../.tack/pins.toml);
  lib = pins.nixpkgs.lib;
  optLib = import ../lib/option-constructors.nix {inherit lib;};
  inherit (import ../lib/host-options.nix {inherit lib optLib;}) hostOptions flakeHostOptions;
  hostLib = import ../lib/host-lib.nix {inherit lib;};
  features = import ../lib/features.nix {
    inherit lib;
    self = root;
  };
  # lib/features.nix rooted somewhere else, so a symlinked feature dir loads in isolation.
  featuresAt = dir:
    import ../lib/features.nix {
      inherit lib;
      self = dir;
    };
  # lib/hosts.nix rooted somewhere else, so fixture hosts load in isolation.
  hostsAt = dir:
    import ../lib/hosts.nix {
      inherit lib hostLib hostOptions;
      self = dir;
    };
  # The loader's own package set, keyed by system: unfree allowed, tackPins and flakePackages
  # injected, and `pkgs.unstable` present, so a suite can callPackage a feature's _package.nix
  # exactly as production does. Lazy — suites that never touch it pay nothing for the eval.
  # A let binding, not an attrset member, so fixtureHost below can pass it to the builders.
  pkgsSet =
    (import ../lib/default.nix {
      inherit lib;
      self = root;
      inputs = pins;
    }).pkgsFor.x86_64-linux;

  # lib/builders.nix itself, so a fixture host resolves its modules, narrows host facts and
  # gets specialArgs exactly as production does — a hand-written module list here would be a
  # second copy of the builder.
  builders = import ../lib/builders.nix {
    inherit lib features flakeHostOptions optLib;
    inputs = pins;
    self = root;
  };

  # A fixture host record shaped like lib/hosts.nix's output: featureNames are the features to
  # import, featureValues the feature option values to set. isNixOS drives whether josh is an
  # admin.
  fixtureHost = isNixOS: featureNames: featureValues: {
    name = "fixture";
    system = "x86_64-linux";
    inherit isNixOS;
    # The fleet default, filled by lib/hosts.nix from the schema on a real host; a suite that
    # exercises another vendor overrides it (`// {gpuVendor = "intel"}`).
    gpuVendor = "amd";
    features = featureNames;
    users.josh = {isAdmin = isNixOS;};
    osUsernames = ["josh"];
    adminUsernames = lib.optionals isNixOS ["josh"];
    hmUsernames = ["josh"];
    pkgs = pkgsSet;
    nixosModules = [];
    # A feature that declares no options (hm-piweb) has no `features` namespace to set, so an
    # empty featureValues contributes no homeModules entry rather than an undefined-option error.
    homeModules.josh = lib.optionals (featureValues != {}) [{features = featureValues;}];
  };

  # lib/filesystems.nix, exported so the suites and the builders' specialArgs read one module
  # set instead of re-importing it. Lazy.
  fs = import ../lib/filesystems.nix {
    inherit lib;
    inherit (pins) nixpkgs;
  };

  # A feature's own derivation, called exactly as production does: callPackage against the package
  # set the loader hands the modules. Lazy, so a suite that names no package pays nothing.
  featurePackage = name: pkgsSet.callPackage ../features/hm-${name}/_package.nix {};
  # The same call against the unstable set, which is what hm-brave builds against; `args` only for
  # a derivation that takes arguments the package set cannot supply.
  unstablePackage = name: args: pkgsSet.unstable.callPackage ../features/hm-${name}/_package.nix args;

  # The derivations our feature _package.nix files produce, called exactly as production does
  # (hm-brave reads pkgs.unstable, hm-zed picks the noFHS variant). Written once for wrap.nix,
  # home.nix and configs.nix; forcing only pname/outPath builds nothing.
  rawFeaturePkgs = {
    brave = unstablePackage "brave" {gpuVendor = "amd";};
    zed = (featurePackage "zed").noFHS;
    ghostty = featurePackage "ghostty";
  };
  # The whole graphics helper (lib/graphics.nix), against the unstable set hm-brave builds on: a
  # suite asserts the same pins the production wrapper ships, instead of restating them. Lazy.
  # The whole graphics helper (lib/graphics.nix) for one vendor, against the unstable set hm-brave
  # builds on: a suite asserts the same pins the production wrapper ships, instead of restating
  # them. Lazy, and the vendor is required -- there is no default row to fall back to.
  graphics = vendor:
    (import ../lib/graphics.nix {inherit lib;}) {
      pkgs = pkgsSet.unstable;
      inherit vendor;
    };

  # The Home Manager config a host's `josh` user ends up with, on both sides of the builder: a
  # standalone host builds a homeConfiguration, a NixOS host has the same config under
  # `home-manager.users.josh`. Lazy — a suite that never forces it pays nothing.
  hmCfg = host:
    if host.isNixOS
    then (builders.buildNixosConfigurations {"${host.name}" = host;}).${host.name}.config.home-manager.users.josh
    else (builders.buildHomeConfigurations {"${host.name}" = host;})."josh@${host.name}".config;
  # The NixOS half of the same fact: a NixOS host's own `config`. Lazy, like hmCfg.
  nixosCfg = host:
    (builders.buildNixosConfigurations {"${host.name}" = host;}).${host.name}.config;
  # Options NixOS and Home Manager declare but a bare `lib.evalModules` does not: a unit test
  # of a module that writes warnings or assertions has to declare them to read them back.
  # Types match the real ones closely enough.
  # Option paths the desktop feature modules write (nixos-kde, nixos-gnome). NixOS declares
  # these; a bare `lib.evalModules` does not, and an undefined option is an eval error.
  desktopStubs = let
    boolOpt = lib.mkOption {
      type = lib.types.bool;
      default = false;
    };
    strOpt = lib.mkOption {
      type = lib.types.str;
      default = "";
    };
  in {
    options = {
      services = {
        xserver = {
          enable = boolOpt;
          xkb = {
            layout = strOpt;
            variant = strOpt;
          };
        };
        displayManager = {
          gdm.enable = boolOpt;
          sddm = {
            enable = boolOpt;
            wayland.enable = boolOpt;
          };
        };
        desktopManager = {
          plasma6.enable = boolOpt;
          gnome.enable = boolOpt;
        };
        gnome.gnome-keyring.enable = boolOpt;
      };
      programs.dconf.enable = boolOpt;
      # gnome.nix hands a package here; attrs keeps the check satisfied without
      # instantiating anything.
      environment.systemPackages = lib.mkOption {
        type = lib.types.listOf lib.types.attrs;
        default = [];
      };
    };
  };

  # A bare module eval over suite modules: warnings and assertions declared, the
  # suite's own stub options added, and no NixOS or Home Manager module set pulled in. Only the
  # plumbing is shared; the stubs a suite needs to read back stay in that suite.
  bareEval = stubs: attrs: specialArgs:
    (lib.evalModules {
      modules = [assertWarnStubs] ++ stubs ++ [attrs];
      inherit specialArgs;
    }).config;

  assertWarnStubs = {
    options.warnings = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
    };
    options.assertions = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options.assertion = lib.mkOption {
          type = lib.types.bool;
          default = true;
        };
        options.message = lib.mkOption {
          type = lib.types.str;
          default = "";
        };
      });
      default = [];
    };
  };

  # Failed assertions as data. A bare eval does not throw on them (throwing is
  # `lib.asserts.checkAssertWarn`'s job, which the build path runs), so a suite can assert on
  # the messages. Forcing a *host's* `config.assertions` would force `config.warnings` too.
  failingAssertions = cfg: builtins.filter (a: !a.assertion) cfg.assertions;

  # The name a package reports: `pname`, falling back to `name`. One binding, because the rule is
  # spelled out in every helper below and in the suites that read package lists directly.
  pkgName = p: p.pname or p.name;
  # The copies of one derivation that reached a package list, by name. The name lives on the
  # derivation (`pname`, falling back to `name`); `set ? name` only accepts a literal path.
  # An attrset key is not in scope inside the attrset, so this is one binding.
  pkgNamed = ps: name: lib.filter (p: pkgName p == name) ps;
  # Existence, lazily: `lib.any` stops at the first match, so a hit never forces the packages
  # after it (tests/loader.nix asserts that with a throwing later element). The full-scan forms
  # below are for counting, where forcing everything is the point.
  hasPkg = ps: name: lib.any (p: pkgName p == name) ps;
  # Copies on PATH: a feature that lands twice is a config bug, not a host choice.
  countPkg = ps: name: builtins.length (pkgNamed ps name);
  # The package a config ships by name, and its executable's text. One definition, because both
  # inference backend suites (valinor, pyroclast) read their wrapper and writer through it.
  pkgOf = name: c:
    lib.findFirst (p: pkgName p == name) (throw "no ${name} package") c.home.packages;
  textOf = name: c: builtins.readFile (lib.getExe (pkgOf name c));
  # The first ExecStart of a unit: home-manager gives it as a one-element list.
  execOf = u: builtins.head u.Service.ExecStart;

  # The shared shape of an inference backend (hm-valinor, hm-pyroclast): the mkServerUnit
  # template, the Environment the wrapper reads, the wrapper's argv contract, the router
  # fragment, and the without-router switch. Each harness call returns a nix-unit test
  # ({expr, expected}) for one backend, so the suites keep only their delta: the env values
  # and the wrapper extras that are backend-specific. `feature` is the lowercase feature
  # name (valinor, pyroclast); the env prefix is its uppercase form.
  backendUnitTest = feature: cfg: let
    unit = cfg.systemd.user.services."${feature}-server@";
  in {
    expr = {
      exec = builtins.head unit.Service.ExecStart;
      bindsTo = unit.Unit.BindsTo or [];
      memlock = unit.Service.LimitMEMLOCK or null;
      startTimeout = unit.Service.TimeoutStartSec;
      stopTimeout = unit.Service.TimeoutStopSec;
      killMode = unit.Service.KillMode;
    };
    expected = {
      exec = "${lib.getExe (pkgOf "${feature}-server" cfg)} %i";
      bindsTo = ["llama-swap.service"];
      memlock = null;
      startTimeout = 0;
      stopTimeout = 5;
      killMode = "control-group";
    };
  };

  # `fields` maps a check name to {prefix, expected}; `omitted` lists prefixes that must be
  # absent from Environment (a userspace document, not an option, is the usual one).
  backendEnvTest = feature: cfg: fields: omitted: let
    unit = cfg.systemd.user.services."${feature}-server@";
    envOf = prefix:
      lib.findFirst (e: lib.hasPrefix prefix e) (throw "no ${prefix} in the unit's Environment") unit.Service.Environment;
    expr =
      lib.mapAttrs (_: f: envOf f.prefix) fields
      // lib.genAttrs omitted (prefix: !(builtins.any (lib.hasPrefix prefix) unit.Service.Environment));
  in {
    inherit expr;
    expected =
      lib.mapAttrs (_: f: f.expected) fields
      // lib.genAttrs omitted (_: true);
  };

  # The wrapper contract every backend shares: the shared parser app, the config-dir env,
  # the default port, extraServeArgs verbatim (escapeShellArgs quoting), no extras by
  # default, no baked model, and no independent parser. `extra` carries the backend's own
  # predicates (engine policy, pre-exec, command prefix, HIP setup).
  backendWrapperTest = feature: port: wrapperText: extraWrapperText: extra: let
    base = {
      sharedApp =
        lib.hasInfix "inference-router.py" wrapperText
        && lib.hasInfix "--config-dir" wrapperText
        && lib.hasInfix "${lib.toUpper feature}_CONFIG_DIR" wrapperText;
      portDefault = lib.hasInfix "--port-default ${toString port}" wrapperText;
      extrasVerbatim = lib.hasInfix "'--extra-arg=--bind' '--extra-arg=0.0.0.0'" extraWrapperText;
      noExtrasByDefault = !lib.hasInfix "--extra-arg=" wrapperText;
      noBakedModel = !lib.hasInfix "${lib.toUpper feature}_MODEL" wrapperText;
      noIndependentParser =
        !lib.hasInfix "jq" wrapperText && !lib.hasInfix "mapfile" wrapperText;
    };
    expr = base // extra;
  in {
    inherit expr;
    expected = lib.genAttrs (lib.attrNames expr) (_: true);
  };

  backendFragmentTest = feature: port: writerText: let
    expr = {
      fileName = lib.hasInfix "${feature}.yaml" writerText;
      sharedApp = lib.hasInfix "inference-router.py --write-fragment" writerText;
      scansDir = lib.hasInfix "--config-dir" writerText;
      keeperBaked = lib.hasInfix "${feature}-router-keep" writerText;
      stopPattern = lib.hasInfix "--unit" writerText && lib.hasInfix "${feature}-server@" writerText;
      proxy = lib.hasInfix "--port-default ${toString port}" writerText;
    };
  in {
    inherit expr;
    expected = lib.genAttrs (lib.attrNames expr) (_: true);
  };

  # The router is the switch: without it there is no unit, no keeper and no fragment writer,
  # but the engine package still ships. `engineName` is the package name (valinor, pyroclast).
  backendWithoutRouterTest = feature: engineName: let
    # Opted out explicitly: router.enable defaults true, so a bare listing
    # without hm-llamaswap would hit the mkRouterConfig assertion instead.
    c = hmCfg (fixtureHost false ["hm-${feature}"] {${feature} = {router.enable = false;};});
  in {
    expr = {
      hasEngine = hasPkg c.home.packages engineName;
      hasUnit = builtins.attrNames c.systemd.user.services == [];
    };
    expected = {
      hasEngine = true;
      hasUnit = true;
    };
  };

  # The opt-out default: listing the backend with hm-llamaswap and saying
  # nothing routes it -- router.enable defaults true, so the unit ships.
  backendRouterDefaultTest = feature: let
    c = hmCfg (fixtureHost false ["hm-${feature}" "hm-llamaswap"] {${feature} = {};});
  in {
    expr = {
      routerEnable = c.features.${feature}.router.enable;
      hasUnit = builtins.hasAttr "${feature}-server@" c.systemd.user.services;
    };
    expected = {
      routerEnable = true;
      hasUnit = true;
    };
  };

  # The enforcement behind the opt-out default: a bare listing (router.enable
  # defaults true) without hm-llamaswap is a config error, not a silently
  # unrouted model -- mkRouterConfig's assertion names the missing feature.
  backendRouterNeedsRouterTest = feature: {
    expr = (hmCfg (fixtureHost false ["hm-${feature}"] {${feature} = {};})).systemd.user.services;
    expectedError = {
      type = "ThrownError";
      msg = "needs \"hm-llamaswap\"";
    };
  };

  # A check is {name, ok}. A false `ok` is collected and reported together;
  # an expression that throws fails the suite loudly, which is the point.
  ck = name: cond: {
    inherit name;
    ok = cond;
  };

  # A suite prints "OK <name>" with its check count, or throws naming every failing check. The
  # count is on the verdict line so the gate never prints "ok" for a suite that proves less than
  # it used to; tests/floors.sh holds the same number as a floor. An empty check list throws: a
  # suite that contributes nothing must fail the gate, not pass vacuously.
  suite = name: checks: let
    failed = map (c: c.name) (builtins.filter (c: !c.ok) checks);
  in
    if checks == []
    then throw "${name}: contributes no check"
    else if failed == []
    then "OK ${name} (${toString (builtins.length checks)} checks)"
    else throw "${name}: FAILED ${lib.concatStringsSep ", " failed}";
in {
  inherit lib optLib pins pinsToml nixosCfg flake features featuresAt hostLib hostsAt fixtureHost hmCfg bareEval assertWarnStubs desktopStubs failingAssertions pkgName pkgNamed hasPkg countPkg pkgOf textOf execOf backendUnitTest backendEnvTest backendWrapperTest backendFragmentTest backendWithoutRouterTest backendRouterDefaultTest backendRouterNeedsRouterTest ck suite fs featurePackage unstablePackage rawFeaturePkgs graphics;
  hosts = hostsAt root;
  pkgs = pkgsSet;
}
