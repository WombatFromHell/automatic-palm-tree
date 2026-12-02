# The release asset .tack pinned for iets: one static-pie musl binary, so nothing here compiles.
# The fetch and its hash are tack's; the copy, the version stamp check and the pin-derived meta are
# modules/packages/pinned-release.nix.
{
  pkgs,
  tackPins,
  pinnedAssetPlatform,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset, so the version is
  # the tag `tack update iets` discovered and sha256 is the hash of the binary it fetched. The pin
  # is named for the client this feature exposes, and unlike pi/xilo there is no tarball: the asset
  # itself is the file (`unpack = "file"`).
  pin = tackPins._meta.iets;
in
  pkgs.callPackage ../../modules/packages/pinned-release.nix {
    inherit pin;
    # tack's flat-unpacked pin resolves to the asset itself, so $src IS the binary. It is read-only
    # and already executable; cp reads it fine and the copy lands writable.
    src = tackPins.iets;
    pname = "iets";
    binary = "$src";
    mainProgram = "iets";
    description = "iets — a Nix evaluator that runs the Nix language in-process, as a nix client";
    homepage = "https://github.com/numtide/iets";
    license = pkgs.lib.licenses.lgpl21Plus;
    systems = [pinnedAssetPlatform];
  }
