# Home suite: the standalone (non-NixOS) host, evaluated through the flake's own
# outputs. No build. ~7s serial -- the widest eval in the gate (~1GB), so it is the wave's floor.
#
# Expectations here are derived from the host's own module and from what the configuration
# actually installs, never from a list of features this host happens to enable. A host gaining
# or losing a feature stays green; what is pinned is the shape of what a feature does.
let
  s = import ./support.nix;
  inherit (s) lib ck suite;

  hm = s.flake.outputs.homeConfigurations."josh@methyl-bazzite";
  cfg = hm.config;

  # The host's own module, called the way the loader calls it: its feature list and its
  # hand-written home module are the expectations, so neither is duplicated here.
  host = (import ../hosts/methyl-bazzite.nix) {inherit (s) hostLib;};

  # The derivations our feature _package.nix files produce, called exactly as production does
  # (support.nix's rawFeaturePkgs). Only pname and outPath are forced, so nothing is built.
  raw = s.rawFeaturePkgs;
  rawPkgs = lib.attrValues raw;
  # Production installs the graphics-wrapped layer for GPU apps (lib/graphics.nix, composed in
  # the feature home.nix), so "a feature derivation reaches PATH" accepts the raw derivation or
  # its wrapper, by the name each reports.
  graphicsWith =
    ((import ../lib/graphics.nix {inherit lib;})
      {
        pkgs = s.pkgs.unstable;
        mesa = s.pkgs.unstable.mesa;
      }).wrap;

  # Two features no real host enables (hm-ghostty and hm-pi). The zram tier of nixos-swap has
  # no host either and is covered by fixture hosts in tests/swap.nix.
  # A fixture host asks for them through the same builder, so the effect is what gets checked.
  # hm-nixgl is part of the ask: ghostty's GPU wrapper is a no-op without it, exactly as on NixOS.
  # hm-base reads tack through the input's own package set (`flakePackages`).
  tack = s.pkgs.flakePackages.tack.x86_64-linux.tack;
  fx = s.hmCfg (s.fixtureHost false ["hm-ghostty" "hm-nixgl" "hm-pi"] {});
  # The copies of one derivation that reached a package list, by the name the package reports
  # (support.nix's pkgName). One rule, used on both sides of the builder: a fixture and a host must
  # not answer the question differently.
  installedIn = ps: pkg: s.pkgNamed ps (s.pkgName pkg);
  fxInstalled = installedIn fx.home.packages;

  # The router prunes stale fragments at activation, so two fixtures list the same backend with
  # its router on and off: the allowlist is the only thing that differs between them.
  routed = s.hmCfg (s.fixtureHost false ["hm-llamaswap" "hm-strata"] {strata.router.enable = true;});
  unrouted = s.hmCfg (s.fixtureHost false ["hm-llamaswap" "hm-strata"] {});
  # hm-ank is the pinned release binary, handed straight to home.packages: it is a CLI with
  # no GPU, so there is no nixGL wrapper to look for. Identity is name + version, never outPath —
  # forcing that would download the asset behind the pin, exactly as the yazi check below.
  ank = s.featurePackage "ank";
  ankPin = s.pkgs.tackPins._meta.ank;

  # hm-pi unpacks a pinned release asset and adds a wrapper, so only pname/version are forced here:
  # forcing outPath is the download. The wrapper running is the derivation's own installCheckPhase,
  # at build time; what the eval tier can see is the shell the derivation ships.
  pig = s.featurePackage "pi";
  pigPin = s.pkgs.tackPins._meta.pi;
  # The copies of one derivation that reached PATH. Absence is allowed — which GUI features a
  # host enables is the host's business — so the companion check below keeps this from going
  # vacuous on a host with no GUI feature at all.
  installed = installedIn cfg.home.packages;

  # Home Manager's own module set cannot be evaluated standalone (its
  # modules/default.nix needs the builder's `configuration` argument), and every
  # feature module the profiles enable is already imported by the host config, so
  # re-adding one is a duplicate declaration. Feature-module coverage therefore
  # comes from the real configuration below, plus the loader's path resolution
  # (tests/loader.nix).

  checks = [
    (ck "the standalone host produces exactly one home configuration"
      (lib.attrNames s.flake.outputs.homeConfigurations == ["josh@methyl-bazzite"]))
    (ck "username and home directory come from the builder"
      ((cfg.home.username == "josh") && (cfg.home.homeDirectory == "/home/josh")))
    (ck "genericLinux is the target for a non-NixOS host" cfg.targets.genericLinux.enable)

    # A feature attr that exists but is disabled means the module was imported and then switched
    # off, which is a config bug rather than a host choice; and every `hm-` entry the host lists
    # must resolve to a home module, so a typo or a feature dir without a home.nix cannot be
    # dropped silently by the loader. Attrs without an `enable` (hm-nixgl has only `wrapper`)
    # are always active, so they count as enabled.
    (ck "every feature the configuration declares is enabled"
      (lib.all (f: cfg.features.${f}.enable or true) (lib.attrNames cfg.features)))
    (ck "the host's home features all resolve to a home module"
      (let
        hmFeatures = lib.filter (f: lib.hasPrefix "hm-" f) (host.features or []);
      in
        hmFeatures
        != []
        && lib.length (s.features.resolveFeaturePaths hmFeatures "home") == lib.length hmFeatures))

    # The host's own module promises packages; what it promises is what this checks, so editing
    # that module cannot make the suite red. Modules are called with the loader's package set --
    # a module needing more of the builder's extra args would throw loudly here.
    (ck "host-authored home modules reach the configuration"
      (let
        authored = lib.concatMap (m: (m {inherit (s) pkgs;}).home.packages or []) (host.homeModules.josh or []);
      in
        authored != [] && lib.all (p: lib.elem p cfg.home.packages) authored))
    (ck "profile features reach the configuration" (lib.all (s.hasPkg cfg.home.packages) ["fish" "tmux" "sops"]))
    # Home Manager release-26.05 has no programs.tack, so the 1.x clash is a NixOS-side risk
    # (asserted in tests/configs.nix); here the claim is that the tagged package lands once.
    (ck "hm-base ships tack 2.x once, from its own input"
      (installed tack == [tack]))
    (ck "the age utilities sit beside the sops wrappers, so age-keygen and `sops edit` work from a shell"
      (lib.all (s.hasPkg cfg.home.packages) ["age"]))
    (ck "hm-nixgl installs its wrappers"
      ((cfg.lib.nixGL ? wrappers) && (lib.attrNames cfg.lib.nixGL.wrappers == ["mesa" "mesaPrime" "nvidia" "nvidiaPrime"])))

    # On a non-NixOS host hm-nixgl supplies the nixGL packages itself, so the derivation that
    # lands on PATH must differ from the plain one -- and must land exactly once, because
    # hm-brave relies on programs.chromium installing its finalPackage rather than adding a
    # second copy here.
    (ck "hm-nixgl supplies nixGL packages on this non-NixOS host"
      (!isNull cfg.targets.genericLinux.nixGL.packages))
    (ck "this host uses the default nixGL wrapper" (cfg.targets.genericLinux.nixGL.defaultWrapper == "mesa"))

    # On a non-NixOS host nothing can set kernel.yama.ptrace_scope (features/hm-brave/nixos.nix
    # only exists for NixOS), so activation must tell the user to set it themselves.
    (ck "the standalone host prints a ptrace hint at activation"
      (lib.hasAttr "bravePtraceHint" cfg.home.activation))
    (ck "the hint names the sysctl key and the command to set it"
      (lib.hasInfix "kernel.yama.ptrace_scope" cfg.home.activation.bravePtraceHint.data
        && lib.hasInfix "sudo sysctl kernel.yama.ptrace_scope=1" cfg.home.activation.bravePtraceHint.data))
    (ck "this host installs at least one package from a feature derivation"
      (lib.any (pkg: installed pkg != [] || installed (graphicsWith pkg) != []) rawPkgs))
    # Installation contract only: a feature package reaches PATH at most once. Whether a feature
    # wraps its package is wrap.nix's contract (brave's wrap is the graphics helper, not nixGL),
    # not pinned here.
    (ck "every installed feature package reaches PATH exactly once"
      (lib.all (pkg: let ps = installed pkg; in ps == [] || lib.length ps == 1) rawPkgs))

    # The two features no real host enables yet: pig lands on PATH unwrapped (a plain binary, not a
    # GPU app), ghostty lands wrapped exactly once.
    (ck "a fixture host asking for hm-ghostty gets the wrapped package exactly once"
      ((lib.length (fxInstalled raw.ghostty))
        == 1
        && (lib.head (fxInstalled raw.ghostty)).outPath != raw.ghostty.outPath))
    # One package object carries both `pi` and `pi-start`, so the count is one, not two; the version
    # One package object carries both `pig` and the `pi` wrapper, so the count is one, not two; the
    # version is the release version the pinned tag carries, which is what a bump would move.
    (ck "a fixture host asking for hm-pi gets it on PATH exactly once, unwrapped, at the pinned release"
      ((lib.length (fxInstalled pig))
        == 1
        && (lib.head (fxInstalled pig)).outPath == pig.outPath
        && (lib.head (fxInstalled pig)).version == pigPin.version
        && (lib.head (fxInstalled pig)).meta.mainProgram == "pig"))
    # The eval tier cannot run the wrapper, so it reads the shell the derivation ships: bin/pi sets
    # PIG_USE_PI_DIRS and execs the copied pig, and the check stamps on the `version` subcommand --
    # `pig --version` prints the Pi version pig follows, not the release this pin names.
    (ck "hm-pi ships pi as a wrapper over the pinned pig, on Pi's directories, and stamps on the subcommand"
      (lib.hasInfix "PIG_USE_PI_DIRS=1" pig.drvAttrs.installPhase
        && lib.hasInfix "$out/bin/pi" pig.drvAttrs.installPhase
        && lib.hasInfix "/bin/pig" pig.drvAttrs.installPhase
        && lib.hasInfix " version | grep -q" pig.drvAttrs.installCheckPhase
        && !(lib.hasInfix "--version" pig.drvAttrs.installCheckPhase)))

    # The pinned release build is what the program module installs. The upstream wrapper inherits
    # pname/version from the unwrapped package, so `version` reads back as the version the lock
    # names for the release. Only `version` is forced: forcing outPath would fetch the zip behind
    # the pin.
    (ck "programs.yazi installs the pinned release build"
      (cfg.programs.yazi.enable
        && (cfg.programs.yazi.package.version == s.pkgs.tackPins._meta.yazi.version)))

    # The CLI reaches PATH through home.packages, exactly once, carrying the tag version the lock
    # version. This is the `~/.cargo/bin` promise in eval form: the package is a store derivation,
    # so there is no cargo-install step that could write into the home directory.
    (ck "the standalone host gets the pinned ank-cli on PATH exactly once"
      (lib.length (installed ank) == 1 && (lib.head (installed ank)).version == ankPin.version))

    # hm-base ships packages, not program flags; that contract shows up in the
    # host's own package list, which is what the profile actually promises.
    (ck "hm-base's CLI packages land in home.packages"
      (lib.all (s.hasPkg cfg.home.packages) ["fish" "starship" "ripgrep" "atuin"]))

    # Its must-throw side lives in tests/loader.nix, since this suite forces a real host
    # config and so stays outside the nix-unit process.

    # A backend that leaves the host's feature list leaves its fragment in the config dir and
    # nothing live is left to rewrite it, so the router prunes at activation. The allowlist is
    # inferred from config.features, never declared per feature: a fragment survives while its
    # feature is listed and routing, and dies when either stops being true.
    (ck "the router prunes fragments no routing feature owns"
      (lib.hasAttr "pruneStaleFragments" cfg.home.activation
        && (let
          # The keep list is one line of the activation script, so it is read off that line rather
          # than matched anywhere in the script text.
          data = cfg.home.activation.pruneStaleFragments.data;
          line = lib.head (lib.filter (l: lib.hasInfix "keep=\"" l) (lib.splitString "\n" data));
          keep = lib.filter (n: n != "") (lib.splitString " " (lib.head (lib.match " *keep=\" ([^\"]*)\"" line)));
          listed = map (f: lib.removePrefix "hm-" f) (lib.filter (f: lib.hasPrefix "hm-" f) (host.features or []));
        in
          keep != [] && lib.all (n: lib.elem n listed) keep)))
    (ck "a listed backend with its router off is pruned too"
      (lib.hasInfix " strata " routed.home.activation.pruneStaleFragments.data
        && !(lib.hasInfix " strata " unrouted.home.activation.pruneStaleFragments.data)))
  ];
in
  suite "home" checks
