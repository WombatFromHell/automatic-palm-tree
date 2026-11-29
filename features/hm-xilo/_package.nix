{
  lib,
  stdenv,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset, so the version is
  # the tag `tack update xilo` discovered and the hash is of the tarball it fetched.
  pin = tackPins._meta.xilo;
in
  # Upstream ships a static Go binary, so nothing here compiles: no buildGoModule, no vendorHash,
  # no `templ generate` in a preBuild and no tailwindcss_4 for the admin CSS. The tarball holds one
  # file, `xilo` (CLI and `xilo serve` together), and a statically linked binary needs no
  # interpreter rewrite, so no patchelf either.
  stdenv.mkDerivation (finalAttrs: {
    pname = "xilo";
    inherit (pin) version;

    # tack unpacks the locked tarball into a store dir named after the pin, so there is no
    # unpackPhase here and no tar/gzip assumption to keep in sync with upstream.
    src = tackPins.xilo;
    phases = ["installPhase" "installCheckPhase"];
    # The release binary carries its own symbols and Go BuildID; strip has nothing to gain.
    dontStrip = true;

    installPhase = ''
      runHook preInstall

      mkdir -p $out/bin
      # tack's tarball-unpacked pin resolves to the asset named in pins.lock.json, so $src IS the
      # binary (.tack/default.nix: unpacked.outPath + "/" + name), not a directory. It is read-only
      # and already executable; cp reads it fine and the copy lands writable.
      cp "$src" $out/bin/xilo
      chmod +x $out/bin/xilo

      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck

      # A static binary runs from the store with no rewriting, so this is the whole proof that the
      # asset fetched is the one the tag names: xilo stamps the version it was built from.
      $out/bin/xilo --version | grep -q "${finalAttrs.version}"

      runHook postInstallCheck
    '';

    meta = {
      description = "xilo — self-hosted Nix binary cache (CLI and `xilo serve`)";
      homepage = "https://github.com/stubbedev/xilo";
      changelog = "https://github.com/stubbedev/xilo/releases/tag/${pin.tag}";
      license = lib.licenses.mit;
      mainProgram = "xilo";
      # The pinned asset is the linux x86_64 release, the only system this flake's hosts run. The
      # url names the architecture as a literal, so this is what refuses a mismatched host.
      platforms = ["x86_64-linux"];
    };
  })
