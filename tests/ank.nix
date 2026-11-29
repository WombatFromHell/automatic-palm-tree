# nix-unit attributes for features/hm-ank/_package.nix: the `cargo install --git … ank-cli`
# semantics that are visible as evaluated values. Nothing is built and no crate is fetched — these
# force keys of `drvAttrs`, never `outPath`, which is what would pull the crate set behind
# Cargo.lock (same reason tests/home.nix's yazi check forces only `version`).
let
  s = import ./support.nix;
  inherit (s) pkgs;
  # Read straight from the vendored resolver, the way tests/pins.nix does, so the pin's own
  # record is checked rather than the copy the package-set overlay hands out.
  tackPins = import ../.tack;
  pinsToml = builtins.fromTOML (builtins.readFile ../.tack/pins.toml);

  # Called exactly as production does: tackPins arrives through the loader's package set.
  package = pkgs.callPackage ../features/hm-ank/_package.nix {};
  # A frozen pin has no tag to read, so the lock carries a rev and no version; the derivation
  # stores that rev as its `version`, which is what names the derivation.
  pin = tackPins._meta.ank;
in {
  # `cargo install --git https://github.com/haksolot/ank ank-cli` builds one package. The workspace
  # also has auto-discovered `src/bin` targets in ank-core and ank-contract, so an unrestricted
  # build puts four internal tools (`config-keys`, `entity-fields`, `environment`, `exit-codes`) on
  # PATH beside the CLI.
  testAnkBuildsOnlyTheCliPackage = {
    expr = package.drvAttrs.cargoBuildFlags;
    expected = ["-p" "ank-cli"];
  };

  # The binary lands in the store, named after the pinned commit (the house pin stores the commit
  # as `version`, so nixpkgs names the derivation from it). `~/.cargo/bin` is never written: the
  # derivation has no cargo-install step, so the home dir is not part of this build at all.
  # Only derivation attributes are forced — no build, no crate fetch.
  testAnkOutputIsAStorePathNamedForThePin = {
    expr = package.drvAttrs.name;
    expected = "ank-cli-${pin.rev}";
  };

  # Crates are vendored from the committed Cargo.lock, so the build reaches no network and there is
  # no cargoHash to keep in step with the pin. nixpkgs flattens `env` into `drvAttrs`.
  testAnkBuildsOffline = {
    expr = package.drvAttrs.CARGO_NET_OFFLINE;
    expected = "true";
  };

  # Upstream's suite drives real git corpora, and git is not in this build environment, so the
  # derivation ships unchecked — the gate checks its shape instead.
  testAnkShipsUnchecked = {
    expr = package.drvAttrs.doCheck;
    expected = false;
  };

  # The command the package promises, and the pin it was built from: the rev pins.toml freezes,
  # resolved by the lock, and only the one system this flake's hosts run.
  testAnkNamesItsProgramAndPin = {
    expr = {
      mainProgram = package.meta.mainProgram;
      version = package.drvAttrs.version;
      frozen = pinsToml.inputs.ank.frozen;
      systems = package.meta.platforms;
    };
    expected = {
      mainProgram = "ank";
      version = pin.rev;
      frozen = pin.rev;
      systems = ["x86_64-linux"];
    };
  };
}
