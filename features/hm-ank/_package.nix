{
  pkgs,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset, so the version is
  # the tag `tack update ank` discovered and sha256 is the hash of the tarball it fetched.
  pin = tackPins._meta.ank;
in
  # Upstream ships a static-pie musl binary, so nothing here compiles: no rustPlatform, no crate
  # set, no cargoHash to keep in step with the pin. The tarball holds `ank` plus LICENSE, README.md
  # and SKILL.md; the binary needs no interpreter rewrite, so no patchelf either. SKILL.md is not
  # installed — ~/.agents/skills is the user's own tree, and `ank --version` stamps the skill
  # revision built alongside so the pin and the installed skill can be compared without touching it.
  # The copy, the stamp check and the pin-derived meta are modules/packages/pinned-release.nix.
  # ank reads $HOME even for --version, and the build sandbox has no writable one.
  pkgs.callPackage ../../modules/packages/pinned-release.nix {
    inherit pin;
    src = tackPins.ank;
    pname = "ank-cli";
    binary = "$src/ank";
    mainProgram = "ank";
    description = "Ank — task and decision ledger for AI coding agents, with claims backed by git";
    homepage = "https://github.com/haksolot/ank";
    license = pkgs.lib.licenses.asl20;
    # The pinned asset is the linux x86_64 musl release, the only system this flake's hosts run.
    systems = ["x86_64-linux"];
    # The licence ships beside the binary, in the layout Home Manager and nixpkgs read.
    extraInstall = ''
      mkdir -p $out/share/licenses/ank-cli
      cp "$src/LICENSE" $out/share/licenses/ank-cli/LICENSE
    '';
    extraCheck = ''export HOME="$TMPDIR"'';
  }
