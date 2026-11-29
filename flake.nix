{
  description = "Unified dendritic Nix/NixOS/Home-Manager configuration";

  inputs = {
    nixpkgs.url = "https://flakehub.com/f/DeterminateSystems/nixpkgs-26.05-chilled/0.1";
    nixpkgs-unstable.url = "https://flakehub.com/f/NixOS/nixpkgs/0.1";
    #
    # Four inputs still bring their own nixpkgs: kait2en, niri-spicy, nix-cachyos-kernel, and
    # kait2en's `nixpkgs-zfs`. Those are the boundary -- each publishes binaries built against
    # its own rev (nix.channings.me, wombatfromhell.cachix.org, cache.lantian.pub, all named in
    # modules/cache-registry.nix), so repinning one to ours would evaluate it against a rev its
    # CI never built and rebuild locally on the host with the least RAM.
    #
    # Everything else follows ours: beryl-utils/beryl-gamemode are on the same chilled channel
    # and publish no cache, and xilo is on the same nixos-unstable channel and publishes no
    # cache of its own. Deduping them takes the lock from ten `nixpkgs` nodes down to seven.
    #
    kait2en.url = "github:LukeChannings/KaiT2en-NixOS";
    nix-cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel/release";
    # Frozen to the tag: only the tag build substitutes from cache.manic.systems, and the branch
    # head has no substituter and no .drv there, so a moving ref means a Rust build on the host.
    # Its own nixpkgs resolves through tack's vendored resolver at eval, so the lock gains no tree.
    tack.url = "github:manic-systems/tack?ref=v2.0.0";
    xilo = {
      # Channel-compatible: xilo pins github:NixOS/nixpkgs/nixos-unstable, which is what
      # `nixpkgs-unstable` is. Its overrides are channel-wide, not snapshot-specific (go.mod
      # wants 1.27 while nixpkgs' default `go` is 1.26, so it uses go_latest; riscv64 gets the
      # client only because nixpkgs has no tailwindcss_4 there). Builds against our snapshot.
      url = "github:stubbedev/xilo?rev=4528483a1a261f5ed6578606d30526c6a908d1b4"; # v1.2.2
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    #
    # Both are on our chilled channel and publish no cache, so following ours costs them nothing;
    # beryl-gamemode's `gamemode` package is built here, not downloaded.
    beryl-utils = {
      url = "github:WombatFromHell/beryl-utils";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    beryl-gamemode = {
      url = "github:WombatFromHell/beryl-gamemode";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri-spicy.url = "github:WombatFromHell/niri-spicy-builder";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    dms = {
      url = "github:duxlabs-dev/dux-shell";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    dcal = {
      url = "github:duxlabs-dev/dux-calendar";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
    nixgl = {
      url = "github:nix-community/nixGL";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };
  };

  outputs = inputs @ {self, ...}: let
    inherit (inputs.nixpkgs) lib;
    cfg = import ./lib {
      inherit self inputs lib;
    };

    # Systems come from the host records, not from forcing each configuration: naming the checks
    # cost ~500MB of eval RAM walking config.pkgs for every host. Same value as before, since
    # `pkgsFor` is built from host.system, so a host outside this list still cannot hide behind a
    # missing check.
    supportedSystems = lib.unique (map (h: h.system) (lib.attrValues cfg.hostsWithPkgs));

    # A home configuration is keyed "<user>@<host>", so read the host back out of the name.
    hostOf = kind: name:
      if kind == "home"
      then lib.last (lib.splitString "@" name)
      else name;

    # One check per configuration: the derivation `nix flake check` would build for it.
    mkChecks = system: kind: build:
      lib.mapAttrs'
      (name: config: lib.nameValuePair "${kind}-${name}" (build config))
      (lib.filterAttrs
        (name: _config: cfg.hostsWithPkgs.${hostOf kind name}.system == system)
        cfg."${kind}Configurations");
  in {
    inherit (cfg) nixosConfigurations homeConfigurations;

    # Expose checks so `nix flake check` can evaluate them
    checks = lib.genAttrs supportedSystems (
      system:
        (mkChecks system "nixos" (config: config.config.system.build.toplevel))
        // (mkChecks system "home" (config: config.activationPackage))
    );

    # Apps the flake ships as scripts: the eval-only cache pre-flight (lib/cache-check.sh), and
    # the format+lint pipeline (lib/style.sh) that replaces the hand-run alejandra/statix, shfmt/
    # shellcheck and prettier one-liners. runtimeInputs are the flake's own fd/alejandra/statix/
    # shfmt/shellcheck/oxfmt, so `nix run` resolves the tools the pinned nixpkgs pins rather than
    # whatever the host profile installed.
    apps = lib.genAttrs supportedSystems (
      system: let
        pkgs = cfg.pkgsFor.${system};
      in {
        # `nix run` needs an app: {type, program}. writeShellApplication alone is a derivation.
        cache-check = {
          type = "app";
          program = lib.getExe (pkgs.writeShellApplication {
            name = "cache-check";
            text = builtins.readFile ./lib/cache-check.sh;
          });
        };
        style = {
          type = "app";
          program = lib.getExe (pkgs.writeShellApplication {
            name = "style";
            runtimeInputs = [
              pkgs.fd
              pkgs.alejandra
              pkgs.statix
              pkgs.shfmt
              pkgs.shellcheck
              pkgs.oxfmt
            ];
            text = builtins.readFile ./lib/style.sh;
          });
        };
      }
    );

    # `tack update`, the eval gate and the nix-unit tier need these tools; `nix develop` is where
    # they resolve rather than whatever the host installed.
    devShells = lib.genAttrs supportedSystems (
      system: let
        pkgs = cfg.pkgsFor.${system};
      in {
        default = pkgs.mkShell {
          packages = with pkgs;
          # `parallel` is what `bats --jobs` needs; without it bats runs 0 tests and exits 1.
          # `gnupg` is what tests/brave-verify.bats needs to read a published checksum's signature
          # against the vendored keyring; the suite stubs curl/nix but calls real gpg.
            # The tack CLI, from the same input the vendored resolver in .tack/ comes from: this is
            # where `tack update <pin>` runs.
            [curl jq nix bats parallel shellcheck shfmt nix-unit gnupg inputs.tack.packages.${system}.tack]
            ++
            # terraform.sh's tools: the table reader and partition writer, the signature reader, the
            # five filesystem formatters and mtools for reading an ESP that lives in a file
            # (tests/disk-fixture.bash builds its shapes with the same sfdisk terraform.sh uses).
            [util-linux dosfstools mtools e2fsprogs btrfs-progs xfsprogs];
        };
      }
    );
  };
}
