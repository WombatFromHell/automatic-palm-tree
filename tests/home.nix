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

  # Three features no real host enables (hm-dcal, hm-ghostty and hm-pibolt). The zram tier of nixos-swap has
  # no host either and is covered by fixture hosts in tests/swap.nix.
  # A fixture host asks for them through the same builder, so the effect is what gets checked.
  # hm-nixgl is part of the ask: ghostty's GPU wrapper is a no-op without it, exactly as on NixOS.
  # dcal is resolved the way features/hm-dcal/home.nix resolves it.
  dcal = s.pkgs.unstable.flakePackages.dcal.${s.pkgs.unstable.stdenv.hostPlatform.system}.default;
  # hm-base reads tack through the input's own package set, the same way dcal reads dcal.
  tack = s.pkgs.flakePackages.tack.x86_64-linux.tack;
  fx = s.hmCfg (s.fixtureHost false ["hm-dcal" "hm-ghostty" "hm-nixgl" "hm-pibolt"] {});
  # The copies of one derivation that reached a package list, by the name the package reports
  # (support.nix's pkgName). One rule, used on both sides of the builder: a fixture and a host must
  # not answer the question differently.
  installedIn = ps: pkg: s.pkgNamed ps (s.pkgName pkg);
  fxInstalled = installedIn fx.home.packages;

  # hm-ank is a cargo build of a pinned commit, handed straight to home.packages: it is a CLI with
  # no GPU, so there is no nixGL wrapper to look for. Identity is name + version, never outPath —
  # forcing that would fetch the crate set behind Cargo.lock, exactly as the yazi check below.
  ank = s.pkgs.callPackage ../features/hm-ank/_package.nix {};
  ankPin = builtins.fromJSON (builtins.readFile ../features/hm-ank/metadata.json);

  # hm-pibolt is an unpack-and-symlink vendor binary, so only pname/version are forced here: forcing
  # outPath is the download. Its layout is the derivation's own installCheckPhase, at build time.
  pibolt = s.pkgs.callPackage ../features/hm-pibolt/_package.nix {};
  piboltPin = builtins.fromJSON (builtins.readFile ../features/hm-pibolt/metadata.json);

  # The copies of one derivation that reached PATH. Absence is allowed — which GUI features a
  # host enables is the host's business — so the companion check below keeps this from going
  # vacuous on a host with no GUI feature at all.
  installed = installedIn cfg.home.packages;
  wrappedOnce = pkg: let
    ps = installed pkg;
  in
    ps
    == []
    || (lib.length ps == 1 && (lib.head ps).outPath != pkg.outPath);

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
      (lib.any (pkg: installed pkg != []) rawPkgs))
    (ck "every package from a feature derivation is wrapped and on PATH exactly once"
      (lib.all wrappedOnce rawPkgs))

    # The three features no real host enables yet: dcal and pi-bolt land on PATH unwrapped (they
    # are plain binaries, not GPU apps), ghostty lands wrapped exactly once.
    (ck "a fixture host asking for hm-dcal gets dcal on PATH exactly once"
      ((lib.length (fxInstalled dcal)) == 1 && (lib.head (fxInstalled dcal)).outPath == dcal.outPath))
    (ck "its desktop entry points at that binary"
      (lib.hasPrefix "${dcal.outPath}/bin/dcal" fx.xdg.desktopEntries."com.danklinux.dankcalendar".exec))
    (ck "a fixture host asking for hm-ghostty gets the wrapped package exactly once"
      ((lib.length (fxInstalled raw.ghostty))
        == 1
        && (lib.head (fxInstalled raw.ghostty)).outPath != raw.ghostty.outPath))
    # One package object carries both `pi` and `pi-start`, so the count is one, not two; the version
    # is the release version the pinned tag carries, which is what a bump would move.
    (ck "a fixture host asking for hm-pibolt gets it on PATH exactly once, unwrapped, at the pinned release"
      ((lib.length (fxInstalled pibolt))
        == 1
        && (lib.head (fxInstalled pibolt)).outPath == pibolt.outPath
        && (lib.head (fxInstalled pibolt)).version == (lib.removePrefix "bolt-" piboltPin.version)
        && (lib.head (fxInstalled pibolt)).meta.mainProgram == "pi"))

    # The pinned fork build is what the program module installs. The upstream wrapper inherits
    # pname/version from the unwrapped package, so `version` reads back as the pinned commit.
    # Only `version` is forced: forcing outPath would fetch the crate set behind Cargo.lock.
    (ck "programs.yazi installs the pinned fork build"
      (cfg.programs.yazi.enable
        && (cfg.programs.yazi.package.version == (builtins.fromJSON (builtins.readFile ../features/hm-yazi/metadata.json)).version)))

    # The CLI reaches PATH through home.packages, exactly once, carrying the pinned commit as its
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
  ];
in
  suite "home" checks
