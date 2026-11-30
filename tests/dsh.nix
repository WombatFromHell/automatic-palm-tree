# nix-unit attributes for features/hm-dsh/_package.nix: the derivation built from the .tack pin.
# Only `drvAttrs` keys are forced, never `outPath` — no build, no npm fetch (same reasoning as
# tests/home.nix's yazi check forcing only `version`).
let
  s = import ./support.nix;
  # The pin record support.nix resolves, not the copy the package-set overlay hands out.
  inherit (s) pins featurePackage;

  # Invoked the way production does: the pin arrives through the loader's package set.
  package = featurePackage "dsh";

  # The commit the pin names: the archive rev, and the stamp the client build embeds.
  rev = "38a6a5c965aa99ab525161efb7cc5cf1fe62fced";
in {
  # The nar the lock carries is the tree fetchFromGitHub handed this derivation before the move,
  # byte-for-byte: the migration changed the route, not the source.
  testDshLockCarriesTheTreeItReplaced = {
    expr = pins._meta.dsh.narHash;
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
      pnpmDepsHash = "sha256-md84fDBaEnqdQxlsTpaGTkGWWH1dLUGwlSp0EJ+aOA4=";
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
