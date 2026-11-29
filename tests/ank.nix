# nix-unit attributes for features/hm-ank/_package.nix: the release-asset semantics that are
# visible as evaluated values. Nothing is built and no asset is fetched — these force keys of
# `drvAttrs`, never `outPath`, which is what would download the tarball behind the pin.
let
  s = import ./support.nix;
  inherit (s) pkgs;
  # Read straight from the vendored resolver, the way tests/pins.nix does, so the pin's own
  # record is checked rather than the copy the package-set overlay hands out.
  tackPins = import ../.tack;

  # Called exactly as production does: tackPins arrives through the loader's package set.
  package = pkgs.callPackage ../features/hm-ank/_package.nix {};
  # A fixed pin carries no rev: the lock records the asset URL, the tag tack discovered, and the
  # version that tag names, which is what names the derivation.
  pin = tackPins._meta.ank;
in {
  # Upstream's release ships one static-pie musl binary, so nothing here compiles: no configure or
  # build phase, and no patchelf, because there is no dynamic interpreter to rewrite.
  testAnkInstallsOnlyTheBinary = {
    expr = {
      phases = package.drvAttrs.phases;
      nativeBuildInputs = package.drvAttrs.nativeBuildInputs;
    };
    expected = {
      phases = ["installPhase" "installCheckPhase"];
      nativeBuildInputs = [];
    };
  };

  # The store path is named for the version the tag names, and the source it consumes is the
  # hash-pinned unpacked asset: the build reaches no network and no crate set is involved.
  testAnkReadsTheHashPinnedAsset = {
    expr = {
      name = package.drvAttrs.name;
      src = package.drvAttrs.src;
    };
    expected = {
      name = "ank-cli-${pin.version}";
      src = tackPins.ank;
    };
  };

  # The command the package promises, the tag and version the lock resolved for it, whether the
  # build proves the binary runs, and the one system the asset was published for.
  testAnkNamesItsProgramAndPin = {
    expr = {
      mainProgram = package.meta.mainProgram;
      version = package.drvAttrs.version;
      inherit (pin) tag;
      doInstallCheck = package.drvAttrs.doInstallCheck;
      systems = package.meta.platforms;
    };
    expected = {
      mainProgram = "ank";
      inherit (pin) version;
      tag = "v0.9.5";
      doInstallCheck = true;
      systems = ["x86_64-linux"];
    };
  };
}
