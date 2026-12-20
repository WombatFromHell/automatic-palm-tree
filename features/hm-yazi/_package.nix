{
  lib,
  stdenv,
  unzip,
  tackPins,
  pinnedAssetPlatform,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset rather than a
  # source tree, so the tag names the release (its suffix is the commit it was built from) and
  # the lock's sha256 is the zip's bytes. Nothing here auto-discovers a newer one.
  pin = tackPins._meta.yazi;
in
  # The fork ships static musl binaries, so nothing compiles and nothing is patchelf'd: the zip
  # is unpacked and the two executables copied. The nixpkgs wrapper still supplies the helper
  # binaries yazi shells out to and the wrapping (see ./home.nix).
  stdenv.mkDerivation {
    pname = "yazi";
    # The version the lock names for the release, not the commit the tag suffix carries.
    inherit (pin) version;
    src = tackPins.yazi;

    nativeBuildInputs = [unzip];

    # unpack = "file" hands back the raw download, so the derivation unzips itself -- the same
    # shape as features/hm-dsh. -j flattens the release's one top directory, whose name carries
    # the target triple and moves with every rebuilt asset.
    phases = ["unpackPhase" "installPhase"];
    unpackPhase = ''unzip -j "$src"'';

    installPhase = ''
      mkdir -p $out/bin
      install -m755 yazi $out/bin/yazi
      install -m755 ya $out/bin/ya
      # The asset carries the MIT LICENSE beside the binaries; share/licenses/<pname> is where
      # hm-ank and hm-pi put theirs. -D also creates share/, which the nixpkgs wrapper symlinks
      # next to the binaries -- the asset carries no other share payload.
      install -Dm644 LICENSE $out/share/licenses/yazi/LICENSE
    '';

    meta = {
      description = "Blazing fast terminal file manager written in Rust, based on async I/O (yazi-enhanced fork release)";
      homepage = "https://github.com/WombatFromHell/yazi-enhanced";
      downloadPage = "https://github.com/WombatFromHell/yazi-enhanced/releases";
      changelog = "https://github.com/WombatFromHell/yazi-enhanced/releases";
      license = lib.licenses.mit;
      # The nixpkgs wrapper inherits meta.maintainers from this package; the fork has no nixpkgs
      # maintainer entry, so the list stays empty rather than naming someone nixpkgs cannot resolve.
      maintainers = [];
      mainProgram = "yazi";
      platforms = [pinnedAssetPlatform];
      priority = 4; # prefer this override to the nixpkgs variant
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    };
  }
