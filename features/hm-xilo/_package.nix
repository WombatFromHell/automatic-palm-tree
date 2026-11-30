{
  pkgs,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset, so the version is
  # the tag `tack update xilo` discovered and the hash is of the tarball it fetched.
  pin = tackPins._meta.xilo;
in
  # Upstream ships a static Go binary, so nothing here compiles: no buildGoModule, no vendorHash,
  # no `templ generate` in a preBuild and no tailwindcss_4 for the admin CSS. The tarball holds one
  # file, `xilo` (CLI and `xilo serve` together), and a statically linked binary needs no
  # interpreter rewrite, so no patchelf either. The copy, the stamp check and the pin-derived meta
  # are modules/packages/pinned-release.nix.
  pkgs.callPackage ../../modules/packages/pinned-release.nix {
    inherit pin;
    # tack's tarball-unpacked pin resolves to the asset named in pins.lock.json, so $src IS the
    # binary (.tack/default.nix: unpacked.outPath + "/" + name), not a directory. It is read-only
    # and already executable; cp reads it fine and the copy lands writable.
    src = tackPins.xilo;
    pname = "xilo";
    binary = "$src";
    mainProgram = "xilo";
    description = "xilo — self-hosted Nix binary cache (CLI and `xilo serve`)";
    homepage = "https://github.com/stubbedev/xilo";
    license = pkgs.lib.licenses.mit;
    # The pinned asset is the linux x86_64 release, the only system this flake's hosts run.
    systems = ["x86_64-linux"];
  }
