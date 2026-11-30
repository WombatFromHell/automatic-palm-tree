{
  description = "Unified dendritic Nix/NixOS/Home-Manager configuration";

  # No `inputs` block: .tack/pins.toml is the only input declaration. The vendored resolver reads
  # pins.lock.json and returns flake-shaped records (`outPath`, `packages`, `nixosModules`,
  # `overlays`, `inputs`), so the loader below gets exactly what flake inputs used to give it --
  # packages through the package set, module paths through specialArgs -- and the lock stops
  # carrying nixpkgs trees that tack resolves anyway.

  outputs = {self}: let
    # The tack records, resolved from pins.lock.json.
    pins = import ./.tack;
    inherit (pins.nixpkgs) lib;
    cfg = import ./lib {
      inherit self lib;
      inputs = pins;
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
        # Docs preview (lib/mdrender.sh): a loopback node:http server over the named docs. Only the
        # routes it registers answer, so the root lists only the docs being served, and mermaid is
        # straight from the `mermaid` pin in .tack — nothing is written to the repo.
        mdrender = {
          type = "app";
          program = lib.getExe (pkgs.writeShellApplication {
            name = "mdrender";
            runtimeInputs = [pkgs.cmark-gfm pkgs.nodejs-slim];
            runtimeEnv.MERMAID_JS = "${pins.mermaid}";
            text = builtins.readFile ./lib/mdrender.sh;
          });
        };
      }
    );

    # `tack update`, the eval gate and the nix-unit tier need these tools; `nix develop` is where
    # they resolve rather than whatever the host installed. `tack` comes off the pin record, so
    # `tack update <pin>` and the resolver in .tack/ are the same locked ref.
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
            [curl jq nix bats parallel shellcheck shfmt nix-unit gnupg pins.tack.packages.${system}.tack]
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
