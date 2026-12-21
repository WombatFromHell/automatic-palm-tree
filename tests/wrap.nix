# How GUI feature packages reach the profile: hm-brave carries the GPU discovery pins as arguments
# to its own derivation (lib/graphics.nix), zed and ghostty unwrapped -- nixGL is gone
# (ADR-9fd8be7c1555).
# Eval-only — derivations are compared by outPath, never built (pathExists on a derivation would
# force a build, so store-layout facts live in tests/appdir.nix instead).
let
  s = import ./support.nix;
  inherit (s) lib ck suite unstablePackage;

  # A fixture Home Manager config over typed host facts, built by lib/builders.nix through
  # support.nix's hmCfg. Sets passwordStore, the one path where Home Manager overrides the
  # package its program option installs.
  gpuFeatures = ["hm-brave" "hm-zed" "hm-ghostty"];
  fixture = {brave-browser.passwordStore = "basic";};
  host = s.hmCfg (s.fixtureHost false gpuFeatures fixture);
  # The same host with a non-amd GPU: the gpuVendor fact has to reach the pins the wrapper sets.
  intelHost = s.hmCfg (s.fixtureHost false gpuFeatures fixture // {gpuVendor = "intel";});
  # The derivation each feature calls in its raw form, the way production does (support.nix's
  # rawFeaturePkgs): tackPins comes from the overlay, and hm-brave reads pkgs.unstable.
  raw = s.rawFeaturePkgs;
  # hm-brave wraps its bin entries unconditionally, so flags are the only difference between
  # this derivation and the raw one.
  braveWithArgs = unstablePackage "brave" {
    gpuVendor = "amd";
    commandLineArgs = "--password-store=basic";
  };

  # The package each feature hands to its program option, and the package that option actually
  # installs (programs.chromium overrides its package when commandLineArgs are set).
  pkgOf = cfg: {
    brave = cfg.programs.chromium.package;
    zed = cfg.programs.zed-editor.package;
    ghostty = cfg.programs.ghostty.package;
  };
  finalBrave = cfg: cfg.programs.chromium.finalPackage;

  phaseText = p: p.drvAttrs.installPhase;
  occurrences = name: s.countPkg host.home.packages name;

  # pnames as Home Manager sees them: brave's derivation is brave-bin, zed's zed-editor-bin.
  names = lib.attrNames raw;
  featureNames = map (n: raw.${n}.pname) names;
in
  suite "wrap" [
    # hm-brave's package IS the raw derivation: the pins are arguments to it, not a wrapper
    # composed around it, so there is no second store path to keep in step with the first.
    (ck "hm-brave is the raw derivation, pins included"
      ((pkgOf host).brave.outPath == raw.brave.outPath))

    # The vendor fact is load-bearing: the wrapper names the manifest the host's hardware needs,
    # so an intel host is not handed the radeon one, which would hide the real driver.
    (ck "the package pins the manifest the host's gpuVendor names"
      (lib.hasInfix "radeon_icd.x86_64.json" (pkgOf host).brave.drvAttrs.installPhase
        && lib.hasInfix "intel_icd.x86_64.json" (pkgOf intelHost).brave.drvAttrs.installPhase))

    # zed and ghostty reach their program options as-is: no wrap, no helper.
    (ck "zed and ghostty are unwrapped"
      (lib.all (n: (pkgOf host).${n}.outPath == raw.${n}.outPath) ["zed" "ghostty"]))

    # The commandLineArgs override is an option value, so the branch is asserted as one: the
    # flag reaches programs.chromium and the overridden package keeps its identity. A wrapper
    # keeps pname and version -- cannot tell them apart, and reading finalPackage.outPath forces
    # Home Manager's whole chromium override chain (~300MB on top of Brave's dependency closure).
    (ck "programs.chromium applies the commandLineArgs override to the package"
      (lib.head host.programs.chromium.commandLineArgs
        == "--password-store=basic"
        && (finalBrave host).pname == raw.brave.pname
        && (finalBrave host).version == raw.brave.version))

    # Every bin entry is wrapped, so an override's flags reach the browser. The driver directory
    # and xdg-utils belong there whether or not flags are set, and with none --add-flags must not
    # appear at all. The quotes are the point: escapeShellArg keeps the flag one argument.
    (ck "brave's bin entries are always wrapped, and only carry flags when a module sets them"
      (lib.hasInfix "--add-flags '--password-store=basic'" (phaseText braveWithArgs)
        && lib.hasInfix "--prefix LD_LIBRARY_PATH" (phaseText raw.brave)
        && !lib.hasInfix "--add-flags" (phaseText raw.brave)))

    # PATH contract: the program module installs its own package (programs.chromium adds
    # finalPackage, programs.zed-editor adds package), so the feature must not add a second
    # copy — the profile's bin dir needs one entry per program.
    (ck "each feature package reaches home.packages exactly once"
      (lib.all (n: occurrences n == 1) featureNames))

    (ck "the features are on by default and drive their program options"
      (host.features.brave-browser.enable
        && host.features.zed-editor.enable
        && host.features.ghostty.enable
        && host.programs.chromium.enable
        && host.programs.zed-editor.enable
        && host.programs.ghostty.enable))
  ]
