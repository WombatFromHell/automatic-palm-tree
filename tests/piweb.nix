# nix-unit attributes for features/hm-piweb/_package.nix: the pi-web build from the .tack pin.
# Only `drvAttrs` keys are forced, never `outPath` — no build, no npm fetch (same reasoning as
# tests/dsh.nix).
let
  s = import ./support.nix;
  # The pin record support.nix resolves, not the copy the package-set overlay hands out.
  inherit (s) lib pkgs pins featurePackage hmCfg fixtureHost;

  # The units the module declares, read as data. Only fields carrying no store path are forced:
  # ExecStart interpolates the package's outPath, which would build the npm tree.
  units = (hmCfg (fixtureHost false ["hm-piweb"] {})).systemd.user.services;

  # Invoked the way production does: the pin arrives through the loader's package set.
  package = featurePackage "piweb";

  # The commit the pin names: the archive rev, and the version the derivation carries.
  rev = "09d6e5fbb342f22f9abb32d18e83a2953ebd01d3";
in {
  # The nar the lock carries is the tree fetchFromGitHub handed this derivation before the move,
  # byte-for-byte: the migration changed the route, not the source.
  testPiWebLockCarriesTheTreeItReplaced = {
    expr = pins._meta.piweb.narHash;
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

  # The units pi-web installs must not name a store path: the install phase drops the block cli.js
  # copies PI_WEB_PI_PACKAGE_DIR into the unit environment with, so a service start after `tack
  # update` deletes the old path still selects Pi (unset means "select it on every start"). The
  # phase drops it only when the block is there, so re-running it is a no-op, and asserts the outcome
  # afterwards: units must not set PI_WEB_PI_PACKAGE_DIR and PI_WEB_RUNTIME must still be set beside it.
  testPiWebUnitsCarryNoStorePath = {
    expr = {
      dropsPackageDirEnv = !lib.hasInfix "PI_WEB_PI_PACKAGE_DIR_ENV] = stablePiPackageSelection(piPackageDir);" package.drvAttrs.installPhase;
      idempotentAndAssertsOutcome =
        lib.hasInfix "if grep -qF 'const piPackageDir" package.drvAttrs.installPhase
        && lib.hasInfix "still puts PI_WEB_PI_PACKAGE_DIR in the unit environment" package.drvAttrs.installPhase;
      assertsTheDrop = lib.hasInfix "grep -qF 'environment[PI_WEB_PI_PACKAGE_DIR_ENV]'" package.drvAttrs.installPhase;
    };
    expected = {
      dropsPackageDirEnv = true;
      assertsTheDrop = true;
      idempotentAndAssertsOutcome = true;
    };
  };
  # The two units upstream's `pi-web install` writes (serviceRendering.ts:19-28,
  # servicePlan.ts:489-504), declared by Nix so the store tree is the whole installation.
  testPiWebUnitsAreDeclared = {
    expr = {
      sessiond = units ? "pi-web-sessiond";
      web = units ? "pi-web";
    };
    expected = {
      sessiond = true;
      web = true;
    };
  };

  # sessiond: Type=simple, Restart=on-failure + RestartSec=2, WantedBy=default.target.
  testSessiondUnitMatchesUpstream = {
    expr = {
      description = units.pi-web-sessiond.Unit.Description;
      type = units.pi-web-sessiond.Service.Type;
      restart = units.pi-web-sessiond.Service.Restart;
      restartSec = units.pi-web-sessiond.Service.RestartSec;
      wantedBy = units.pi-web-sessiond.Install.WantedBy;
    };
    expected = {
      description = "PI WEB session daemon";
      type = "simple";
      restart = "on-failure";
      restartSec = 2;
      wantedBy = ["default.target"];
    };
  };

  # web: the same shape, plus the weak dependency that pulls the daemon up first
  # (servicePlan.ts:503-504 -- the gateway talks to it over <dataDir>/sessiond.sock).
  testWebUnitWantsSessiond = {
    expr = {
      description = units.pi-web.Unit.Description;
      after = units.pi-web.Unit.After;
      wants = units.pi-web.Unit.Wants;
      restart = units.pi-web.Service.Restart;
    };
    expected = {
      description = "PI WEB server";
      after = ["pi-web-sessiond.service"];
      wants = ["pi-web-sessiond.service"];
      restart = "on-failure";
    };
  };
}
