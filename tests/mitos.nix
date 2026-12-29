# Eval tier for features/hm-mitos. Everything here is a property of the derivation — phases,
# pin identity, meta — none of it builds: forcing name/src/systems builds nothing. The copy, the
# rewrite and the runtime wiring are proved by the build tier — the helper's own installCheck,
# which runs upstream's release gate (--version + --health rust) against the installed bytes.
let
  s = import ./support.nix;
  inherit (s) pins featurePackage;
  pkg = featurePackage "mitos";
  pin = pins._meta.mitos;
in {
  # The .deb is unpacked, not compiled: no build phase, and the check that proves the runtime
  # wiring runs as part of the build itself.
  testMitosUnpacksTheDebAndInstallsTheRewrittenBinary = {
    expr = pkg.drvAttrs.phases;
    expected = [
      "unpackPhase"
      "installPhase"
      "installCheckPhase"
    ];
  };

  # Version and asset identity come from the lock record and nowhere else: the pin names the
  # store path and the version, so a changed pin moves both together.
  testMitosReadsTheHashPinnedAsset = {
    expr = {
      inherit (pkg) name src;
    };
    expected = {
      name = "mitos-${pin.version}";
      src = s.pins.mitos;
    };
  };

  # The program the meta promises, the version the pin names, the check the derivation installs,
  # and the single platform the asset was published for.
  testMitosNamesItsProgramAndPin = {
    expr = {
      mainProgram = pkg.meta.mainProgram;
      version = pkg.drvAttrs.version;
      doInstallCheck = pkg.drvAttrs.doInstallCheck;
      systems = pkg.meta.platforms;
    };
    expected = {
      mainProgram = "ms";
      inherit (pin) version;
      doInstallCheck = true;
      systems = ["x86_64-linux"];
    };
  };
}
