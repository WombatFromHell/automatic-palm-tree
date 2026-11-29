# nix-unit attributes for features/hm-piweb/_package.nix: the pi-web build from the .tack pin.
# Only `drvAttrs` keys are forced, never `outPath` — no build, no npm fetch (same reasoning as
# tests/dsh.nix).
let
  s = import ./support.nix;
  inherit (s) lib pkgs;
  # Read straight from the vendored resolver, like tests/pins.nix, so the pin's own record is
  # what's checked, not the copy the package-set overlay hands out.
  tackPins = import ../.tack;
  pinsToml = builtins.fromTOML (builtins.readFile ../.tack/pins.toml);

  # Invoked the way production does: tackPins comes from the loader's package set.
  package = pkgs.callPackage ../features/hm-piweb/_package.nix {};

  # The commit the pin names: the archive rev, and the version the derivation carries.
  rev = "09d6e5fbb342f22f9abb32d18e83a2953ebd01d3";
in {
  # The pin moved to .tack, so nothing else can name the version. lib/updater.sh stays for the
  # five metadata-backed features; this one holds neither record.
  testPiWebHoldsNoMetadataPin = {
    expr = {
      metadata = builtins.pathExists ../features/hm-piweb/metadata.json;
      updater = builtins.pathExists ../features/hm-piweb/update.sh;
    };
    expected = {
      metadata = false;
      updater = false;
    };
  };

  # Frozen by rev in pins.toml (metadata.json carried strategy = "none", so an ordinary update
  # never moved the pin), and fetched at build time so evaluating a config downloads nothing.
  testPiWebPinIsDeclaredFrozenAndBuildFetched = {
    expr = {
      frozen = pinsToml.inputs.piweb.frozen;
      type = pinsToml.inputs.piweb.type;
      fetch_mode = pinsToml.inputs.piweb.fetch_mode;
    };
    expected = {
      frozen = rev;
      type = "fetch";
      fetch_mode = "build";
    };
  };

  # The freeze has to name the rev the lock actually resolved.
  testPiWebPinStaysFrozenAtTheLockedRev = {
    expr = pinsToml.inputs.piweb.frozen == tackPins._meta.piweb.rev;
    expected = true;
  };

  # The nar the lock carries is the tree fetchFromGitHub handed this derivation before the move,
  # byte-for-byte: the migration changed the route, not the source.
  testPiWebLockCarriesTheTreeItReplaced = {
    expr = tackPins._meta.piweb.narHash;
    expected = "sha256-NR/U7nIpu4YKwI0QPgKzY6TRJqe/ajSwQg96/BYQwms=";
  };

  # A nar pin names the derivation for the commit, not for the v-prefixed tag the release page
  # calls it — unchanged by the move.
  testPiWebIsNamedForItsPin = {
    expr = package.drvAttrs.name;
    expected = "pi-web-${rev}";
  };

  # The build boots the server and polls /health, so the install check is the proof it runs.
  testPiWebInstallsChecked = {
    expr = package.drvAttrs.doInstallCheck;
    expected = true;
  };

  # The dependency cache stays a literal beside the pin: the pinned closure changes with it, so a
  # moved pin must be recomputed here rather than built against the previous cache.
  testPiWebKeepsNpmDepsHashBesideThePin = {
    expr = package.drvAttrs.npmDepsHash;
    expected = "sha256-9/cDPxOCDOpTylmmf1vkz8E/syuHkYrEx2HBL5c5h+8=";
  };

  # The runtime node is the shared slim one every host gets, named in both the install phase and the
  # launcher rewrite; stdenv's shebang patching is off so npm's hooks cannot point it back at the
  # build-time node.
  testPiWebRunsOnTheSharedSlimNode = {
    expr = {
      # splitString, not hasInfix: Nix refuses a store path inside a regex pattern, and hasInfix
      # compiles one.
      namesRuntimeNode = lib.elem "${pkgs.nodejs-slim_24}/bin/node" (lib.splitString "\"" package.drvAttrs.installPhase);
      dontPatchShebangs = package.drvAttrs.dontPatchShebangs;
    };
    expected = {
      namesRuntimeNode = true;
      dontPatchShebangs = true;
    };
  };

  # The command the package promises, built from the pin, and only the one system this flake's
  # hosts run.
  testPiWebNamesItsProgramAndPin = {
    expr = {
      mainProgram = package.meta.mainProgram;
      version = package.drvAttrs.version;
      systems = package.meta.platforms;
    };
    expected = {
      mainProgram = "pi-web";
      version = rev;
      systems = ["x86_64-linux"];
    };
  };
}
