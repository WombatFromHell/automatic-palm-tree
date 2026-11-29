{
  lib,
  stdenv,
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
  stdenv.mkDerivation (finalAttrs: {
    pname = "ank-cli";
    inherit (pin) version;

    # tack unpacks the locked tarball into a store dir named after the pin, so there is no
    # unpackPhase here and no tar/gzip assumption to keep in sync with upstream.
    src = tackPins.ank;
    phases = ["installPhase" "installCheckPhase"];
    # The release binary carries its own symbols and BuildID; strip has nothing to gain.
    dontStrip = true;

    installPhase = ''
      runHook preInstall

      mkdir -p $out/bin $out/share/licenses/ank-cli
      # The unpacked store path is read-only; cp reads it fine, and the copy lands writable.
      cp "$src/ank" $out/bin/ank
      cp "$src/LICENSE" $out/share/licenses/ank-cli/LICENSE

      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck

      # A static-pie binary runs from the store with no rewriting, so this is the whole proof that
      # the asset is the right one. ank reads $HOME even for --version, and the build sandbox has no
      # writable one.
      export HOME="$TMPDIR"
      $out/bin/ank --version | grep -q "${finalAttrs.version}"

      runHook postInstallCheck
    '';

    meta = {
      description = "Ank — task and decision ledger for AI coding agents, with claims backed by git";
      homepage = "https://github.com/haksolot/ank";
      changelog = "https://github.com/haksolot/ank/releases/tag/${pin.tag}";
      license = lib.licenses.asl20;
      mainProgram = "ank";
      # The pinned asset is the linux x86_64 musl release, the only system this flake's hosts run.
      platforms = ["x86_64-linux"];
    };
  })
