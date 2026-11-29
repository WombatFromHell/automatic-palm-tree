# nix-unit attributes for features/hm-dsh/_package.nix: the derivation built from the .tack pin.
# Only `drvAttrs` keys are forced, never `outPath` — no build, no npm fetch (same reasoning as
# tests/home.nix's yazi check forcing only `version`).
let
  s = import ./support.nix;
  inherit (s) pkgs;
  # Read straight from the vendored resolver, like tests/pins.nix, so the pin's own record is
  # what's checked, not the copy the package-set overlay hands out.
  tackPins = import ../.tack;
  pinsToml = builtins.fromTOML (builtins.readFile ../.tack/pins.toml);

  # Invoked the way production does: tackPins comes from the loader's package set.
  package = pkgs.callPackage ../features/hm-dsh/_package.nix {};

  # The commit the pin names: the archive rev, and the stamp the client build embeds.
  rev = "38a6a5c965aa99ab525161efb7cc5cf1fe62fced";
in {
  # The pin moved to .tack, so nothing else can name the version. lib/updater.sh stays for the
  # five metadata-backed features; this one holds neither record.
  testDshHoldsNoMetadataPin = {
    expr = {
      metadata = builtins.pathExists ../features/hm-dsh/metadata.json;
      updater = builtins.pathExists ../features/hm-dsh/update.sh;
    };
    expected = {
      metadata = false;
      updater = false;
    };
  };

  # Frozen by rev in pins.toml (metadata.json carried strategy = "none", so an ordinary update
  # never moved the pin), and fetched at build time so evaluating a config downloads nothing.
  testDshPinIsDeclaredFrozenAndBuildFetched = {
    expr = {
      frozen = pinsToml.inputs.dsh.frozen;
      type = pinsToml.inputs.dsh.type;
      fetch_mode = pinsToml.inputs.dsh.fetch_mode;
    };
    expected = {
      frozen = rev;
      type = "fetch";
      fetch_mode = "build";
    };
  };

  # The freeze has to name the rev the lock actually resolved.
  testDshPinStaysFrozenAtTheLockedRev = {
    expr = pinsToml.inputs.dsh.frozen == tackPins._meta.dsh.rev;
    expected = true;
  };

  # The nar the lock carries is the tree fetchFromGitHub handed this derivation before the move,
  # byte-for-byte: the migration changed the route, not the source.
  testDshLockCarriesTheTreeItReplaced = {
    expr = tackPins._meta.dsh.narHash;
    expected = "sha256-0stwYEjQsZ3dfQbIhEN8kR1B/WxsnWDMZ84HIBDbnKg=";
  };

  # The tarball has no `.git`, so the commit stamp is the pinned rev itself and the derivation
  # is named for it (house pins store the commit as `version`).
  testDshIsNamedForItsPin = {
    expr = package.drvAttrs.name;
    expected = "deepseek-harness-${rev}";
  };

  # The baseline's preBuild exports, made static: commit from the pin, profile "official" as in
  # nixpkgs.
  testDshStampsThePinnedCommitAsOfficial = {
    expr = package.drvAttrs.preBuild;
    expected = ''
      export DSH_CLIENT_COMMIT_HASH="${rev}"
      export DSH_CLIENT_BUILD_PROFILE="official"
    '';
  };

  # The dependency-cache hash and the fork fix stay literals beside the pin: tack's `patches`
  # field resolves through fetchPatched, which needs tack materialize, so the fix is a file.
  testDshKeepsDepsHashAndForkPatchBesideThePin = {
    expr = {
      pnpmDepsHash = package.drvAttrs.pnpmDeps.drvAttrs.outputHash;
      patches = package.drvAttrs.patches;
    };
    expected = {
      pnpmDepsHash = "sha256-GdVkFooNVb4xNnXqjZW6ZbRgGGFhlioYTqbBdFms82g=";
      patches = [../features/hm-dsh/expose-internals-profile-resolution.patch];
    };
  };

  # The baseline installs checked: `dsh --version` runs in-store.
  testDshInstallsChecked = {
    expr = package.drvAttrs.doInstallCheck;
    expected = true;
  };

  # The command the package promises, built from the pin, and only the one system this flake's
  # hosts run — the asset is amd64-only.
  testDshNamesItsProgramAndPin = {
    expr = {
      mainProgram = package.meta.mainProgram;
      version = package.drvAttrs.version;
      systems = package.meta.platforms;
    };
    expected = {
      mainProgram = "dsh";
      version = rev;
      systems = ["x86_64-linux"];
    };
  };
}
