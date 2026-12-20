# nix-unit attributes for features/hm-dsh/_package.nix: the derivation built from the pinned
# release tarball, and the checksum gate that runs before it is copied. Only `drvAttrs` keys, `meta`
# and pin fields are forced, never `outPath` — nothing fetches the 431 MB asset (same reasoning as
# tests/piweb.nix).
let
  s = import ./support.nix;
  # The pin record support.nix resolves, not the copy the package-set overlay hands out.
  inherit (s) lib pins pinsToml featurePackage;

  # Invoked the way production does: the pin arrives through the loader's package set.
  package = featurePackage "dsh";

  # The asset and the manifest it is checked against: one release, two pins, so the two urls have
  # to name the same release directory.
  asset = pins._meta.dsh;
  manifest = pins._meta.dsh-checksums;
  releaseDir = u: lib.concatStringsSep "/" (lib.init (lib.splitString "/" u));
  # The asset's exact basename, which is what the gate is handed and what the manifest must name.
  assetName = lib.last (lib.splitString "/" asset.url);
in {
  # The tag template resolves the release this repo publishes for x64. The arm64 release shares the
  # version, so a template that matched by shape alone could name either; the asset name carries the
  # architecture, and that is what the gate matches on.
  testThePinNamesTheX64AssetOfItsRelease = {
    expr = {
      archInName = lib.hasInfix "-linux-x64-" asset.url;
      noOtherArch = !lib.hasInfix "aarch64" asset.url;
      # The declaration is the template and the lock carries the resolution: both have to name the
      # same asset, so the arch literal appears in the template too.
      declaredUrl = lib.hasInfix "-linux-x64-unsigned.tar.gz" pinsToml.inputs.dsh.url;
    };
    expected = {
      archInName = true;
      noOtherArch = true;
      declaredUrl = true;
    };
  };

  # A checksum manifest pinned to a *different* release verifies nothing: it would name assets this
  # build never fetched. Both pins move together or not at all, so the release directory is shared.
  testTheManifestAndTheAssetAreOneRelease = {
    expr = releaseDir asset.url == releaseDir manifest.url;
    expected = true;
  };

  # The gate runs before anything is extracted, on store paths, with the asset named exactly: a
  # describes another release fails the build instead of verifying nothing.
  testTheChecksumGateRunsBeforeTheCopy = {
    expr = {
      order = package.drvAttrs.phases;
      # Named by pin, not by path: the pin's path carries store context (it is a copy of another
      # derivation's output), and `hasInfix` refuses a context-carrying needle.
      namesBoth =
        lib.all (w: lib.hasInfix w package.drvAttrs.verifyPhase) ["$src" "dsh-checksums" assetName];
    };
    expected = {
      order = ["verifyPhase" "unpackPhase" "installPhase"];
      namesBoth = true;
    };
  };

  # The launcher stays where Electron looks for resources/, *.pak and locales/: $out/bin holds a
  # wrapper around it, not a copy of it, and a missing launcher fails the build rather than the
  # first launch.
  testTheLauncherStaysBesideItsResources = {
    expr = {
      checksItExists = lib.hasInfix "test -x $out/deepseek-harness" package.drvAttrs.installPhase;
      wrapsRatherThanMoves =
        lib.hasInfix "makeWrapper $out/deepseek-harness $out/bin/deepseek-harness" package.drvAttrs.installPhase
        && !lib.hasInfix "mv " package.drvAttrs.installPhase;
    };
    expected = {
      checksItExists = true;
      wrapsRatherThanMoves = true;
    };
  };

  # The desktop entry and icon ship in $out/share, where the desktop search paths look. The entry
  # names the icon instead of carrying a store path, Exec resolves through PATH, and the icon is
  # copied from the AppDir's own resources/, which keeps its copy for Electron's runtime use.
  testTheDesktopEntryNamesTheIconItShips = {
    expr = {
      entry = lib.hasInfix "share/applications/deepseek-harness.desktop" package.drvAttrs.installPhase;
      iconSlot = lib.hasInfix "share/icons/hicolor/512x512/apps/deepseek-harness.png" package.drvAttrs.installPhase;
      iconCopiedFromTheAppDir = lib.hasInfix "$out/resources/icon.png" package.drvAttrs.installPhase;
      namesIcon = lib.hasInfix "Icon=deepseek-harness" package.drvAttrs.installPhase;
      execResolvesThroughPath = lib.hasInfix "Exec=deepseek-harness %U" package.drvAttrs.installPhase;
      # Scoped to the entry+icon install region: build tooling (the asar patch script) legitimately
      # interpolates a store path earlier in installPhase, and the intent is only that the shipped
      # entry/icon carry none.
      noStorePath = !lib.hasInfix "/nix/store" (lib.head (lib.tail (lib.splitString "<<'desktop'" package.drvAttrs.installPhase)));
    };
    expected = {
      entry = true;
      iconSlot = true;
      iconCopiedFromTheAppDir = true;
      namesIcon = true;
      execResolvesThroughPath = true;
      noStorePath = true;
    };
  };

  # The AppDir bundles a headless CLI launcher under resources/. The symlink in bin/ is relative
  # and the launcher resolves its own $0, so the whole chain stays $out-relative and `dsh`
  # reaches PATH through the same home.packages entry as the desktop app.
  testTheCliLauncherIsLinkedIntoBin = {
    expr = lib.hasInfix "ln -s ../resources/runtime/cli/bin/dsh $out/bin/dsh" package.drvAttrs.installPhase;
    expected = true;
  };

  # The version is the release's own, read off the pin: tack's {version} placeholder matches numbers
  # only, so this prerelease tag is carried by named placeholders and the derivation must not
  # reassemble it.
  testDshIsNamedForItsPin = {
    expr = {
      name = package.drvAttrs.name;
      version = package.drvAttrs.version;
    };
    expected = {
      name = "deepseek-harness-${lib.removePrefix "v" asset.tag}";
      version = lib.removePrefix "v" asset.tag;
    };
  };

  # What ships is a prebuilt binary, not source we built: the provenance claim and the one system
  # the asset exists for.
  testDshDeclaresWhatItShips = {
    expr = {
      mainProgram = package.meta.mainProgram;
      provenance = package.meta.sourceProvenance;
      systems = package.meta.platforms;
    };
    expected = {
      mainProgram = "deepseek-harness";
      provenance = [lib.sourceTypes.binaryNativeCode];
      systems = ["x86_64-linux"];
    };
  };
}
