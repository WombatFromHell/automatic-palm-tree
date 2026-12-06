# nix-unit attributes for features/hm-iets: the pinned iets binary and the classic symlink farm
# that puts it on PATH under the name `nix` without replacing the system's nix.
#
# Only `drvAttrs`/`meta` are forced, never `outPath` — no build, no fetch (same reasoning as
# tests/dsh.nix). The farm's layout is proven by tests/iets-classic.nix, which builds it.
let
  s = import ./support.nix;
  inherit (s) lib pins pinsToml pkgs featurePackage fixtureHost hmCfg countPkg;

  lock = builtins.fromJSON (builtins.readFile ../.tack/pins.lock.json);
  package = featurePackage "iets";

  # The farm is not a package-set member: the module builds it against the Nix the host chose,
  # so the suite passes both arguments exactly as features/hm-iets/home.nix does.
  classic = pkgs.callPackage ../features/hm-iets/_classic.nix {
    inherit (pkgs) nix;
    iets = package;
  };

  # Both modes of the loader: a standalone host's home config, and a NixOS host's home config
  # for the same user. features.iets.enable has one namespace, so one value drives both.
  host = fixtureHost true ["hm-iets"] {iets.enable = true;};
  standalone = hmCfg (fixtureHost false ["hm-iets"] {iets.enable = true;});
  nixos = hmCfg host;
  # Bound, not inlined: application binds tighter than a selector, so `s.nixosCfg host.nix.package`
  # reads `.nix` off the host record instead of off the config.
  system = s.nixosCfg host;
in {
  # The url the lock resolved is the asset pins.toml declares for the version it resolved, so a
  # bump moves the tag and the asset name together.
  testIetsPinIsTheAssetItsUrlDeclares = {
    expr =
      lib.replaceStrings
      ["{version}" "{tag}"]
      [pins._meta.iets.version pins._meta.iets.tag]
      pinsToml.inputs.iets.url
      == lock.iets.url;
    expected = true;
  };

  # The sha256 upstream publishes for this asset in its SHA256SUMS. Pinned as a literal: it is the
  # value `tack update` must reproduce, and builtin:fetchurl refuses any other bytes (.tack
  # fetchFixed sets outputHash). A well-formed hash alone would pass a rotated asset.
  testIetsLockCarriesThePublishedHash = {
    expr = lock.iets.sha256;
    expected = "sha256-MMNnbMmY6PvIRnWWDGL46v2zLKh3/amt9go2KVhCJTg=";
  };

  # The derivation is named for the pin's version and checked at install: pinned-release.nix runs
  # `iets --version`, which stamps "iets 0.3.0", so an asset labelled another way fails the build.
  testIetsIsNamedForItsPinAndInstallChecked = {
    expr = {
      version = package.drvAttrs.version;
      mainProgram = package.meta.mainProgram;
      systems = package.meta.platforms;
      doInstallCheck = package.drvAttrs.doInstallCheck;
    };
    expected = {
      version = "0.3.0";
      mainProgram = "iets";
      systems = ["x86_64-linux"];
      doInstallCheck = true;
    };
  };

  # iets is LGPL-2.1-or-later (upstream nix/iets.nix), and the feature ships the release binary,
  # so provenance is binaryNativeCode, not a Rust build.
  testIetsLicenceAndProvenance = {
    expr = {
      license = package.meta.license;
      sourceProvenance = package.meta.sourceProvenance;
    };
    expected = {
      license = lib.licenses.lgpl21Plus;
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    };
  };

  # Opt-in: this changes what `nix` means on PATH, so no host gets it unasked.
  testIetsIsOffByDefault = {
    expr = {
      standalone = (hmCfg (fixtureHost false ["hm-iets"] {})).features.iets.enable;
      nixos = (hmCfg (fixtureHost true ["hm-iets"] {})).features.iets.enable;
    };
    expected = {
      standalone = false;
      nixos = false;
    };
  };

  # One switch installs it in both modes: standalone builds a homeConfiguration, a NixOS host has
  # the same config under home-manager.users.josh. Each package reaches PATH exactly once.
  testIetsInstallsOnceOnBothSides = {
    expr = {
      standalone = {
        iets = countPkg standalone.home.packages "iets";
        classic = countPkg standalone.home.packages "iets-classic";
      };
      nixos = {
        iets = countPkg nixos.home.packages "iets";
        classic = countPkg nixos.home.packages "iets-classic";
      };
    };
    expected = {
      standalone = {
        iets = 1;
        classic = 1;
      };
      nixos = {
        iets = 1;
        classic = 1;
      };
    };
  };

  # Nothing here replaces the system's Nix: `nix.package` is upstream's in both namespaces, so the
  # daemon and `nixos-rebuild` keep it, and no shadowing entry lands on the system path -- the farm
  # reaches PATH through Home Manager's profile alone.
  testIetsLeavesNixPackageAlone = {
    expr = {
      standalone = standalone.nix.package.pname;
      nixosHome = nixos.nix.package.pname;
      systemNix = system.nix.package.pname;
      farmOnSystemPath = countPkg system.environment.systemPackages "iets-classic";
    };
    expected = {
      standalone = "nix";
      nixosHome = "nix";
      systemNix = "nix";
      farmOnSystemPath = 0;
    };
  };

  # PATH precedence comes from Home Manager's profile ordering, not buildEnv priorities: NixOS
  # puts `$HOME/.nix-profile` before `/run/current-system/sw` (users-groups.nix:1000 and
  # programs/environment.nix:28), so the farm's `bin/nix` wins in a login shell on a NixOS host
  # too. Nothing sets meta.priority, and the real nix stays reachable beside the farm.
  testIetsFarmShadowsOnlyTheClassicNames = {
    expr = {
      inherit (classic) shadowed;
      marker = lib.hasInfix "share/iets/real-nix-bin" classic.drvAttrs.buildCommand;
    };
    expected = {
      # argv[0] dispatch: the names iets answers itself, everything else keeps its real target.
      shadowed = [
        "nix"
        "nix-build"
        "nix-shell"
        "nix-instantiate"
      ];
      marker = true;
    };
  };
}
