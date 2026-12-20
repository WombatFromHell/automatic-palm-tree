# The nixGL wrap around a derived package: active on a non-NixOS host, disabled on a NixOS one —
# except hm-brave, which opts out of nixGL entirely (its wrap is lib/graphics.nix, composed in
# the feature home.nix on both hosts); zed and ghostty remain the nixGL-wrapped examples.
# Eval-only — derivations are compared by outPath, never built (pathExists on a derivation would
# force a build, so store-layout facts live in tests/appdir.nix instead).
let
  s = import ./support.nix;
  inherit (s) lib ck suite unstablePackage;

  # Three fixture Home Manager configs over typed host facts, built by lib/builders.nix through
  # support.nix's hmCfg: a NixOS side where the wrap must be a no-op, a standalone side with the
  # default wrapper, and a standalone side choosing an Nvidia one. All set passwordStore, the one
  # path where Home Manager overrides the package its program option installs.
  gpuFeatures = ["hm-nixgl" "hm-brave" "hm-zed" "hm-ghostty"];
  fixture = {brave-browser.passwordStore = "basic";};
  nixosHost = s.hmCfg (s.fixtureHost true gpuFeatures fixture);
  standalone = s.hmCfg (s.fixtureHost false gpuFeatures fixture);
  nvidiaHost = s.hmCfg (s.fixtureHost false gpuFeatures (fixture // {nixgl.wrapper = "nvidiaPrime";}));
  # The derivation before the wrap, called the way production does (support.nix's rawFeaturePkgs):
  # tackPins comes from the overlay, and hm-brave reads pkgs.unstable.
  raw = s.rawFeaturePkgs;
  # The production wrap hm-brave's home.nix composes, for the exact-artifact assertion below.
  graphicsWith =
    ((import ../lib/graphics.nix {inherit lib;})
      {
        pkgs = s.pkgs.unstable;
        mesa = s.pkgs.unstable.mesa;
      }).wrap;

  # hm-brave wraps its bin entries unconditionally, so flags are the only difference between
  # this derivation and the raw one.
  braveWithArgs = unstablePackage "brave" {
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

  # Ghostty's launcher resolves its AppDir from /proc/self/exe, so the wrap must still run the
  # launcher from the AppDir itself. The buildCommand text is the eval-only form of that fact:
  # Home Manager's wrapper links the tree (`cp -rs`) and makeWrapper execs the original launcher
  # through nixGL's combined wrapper. Reading drvAttrs avoids realizing the .drv, so the suite
  # stays eval-only as its header claims. A pattern may not contain a store path (FiFOD guard), so
  # the names are spelled out here rather than read off the derivation.
  # The nixGL wrapper is a script derivation (buildCommand); the feature packages are stdenv
  # derivations whose work lives in installPhase.
  buildText = p: p.drvAttrs.buildCommand;
  phaseText = p: p.drvAttrs.installPhase;
  appDirNamed = "${raw.ghostty.pname}-${raw.ghostty.version}";
  ghosttyWrapText = buildText (standalone.lib.nixGL.wrapGpu raw.ghostty);
  launcherInAppDir =
    lib.hasInfix appDirNamed ghosttyWrapText
    && lib.hasInfix "cp -rs" ghosttyWrapText
    # Order-sensitive: the wrapper must exec through nixGL's combined wrapper, not merely mention it.
    && builtins.match ".*makeWrapper.*nixGLCombinedWrapper.*" ghosttyWrapText != null;

  occurrences = cfg: name: s.countPkg cfg.home.packages name;

  # pnames as Home Manager sees them: brave's derivation is brave-bin, zed's zed-editor-bin.
  names = lib.attrNames raw;
  featureNames = map (n: raw.${n}.pname) names;

  # Identity or a distinct derivation, per feature, on one side.
  side = cfg: wrapped: ns: lib.all (n: ((pkgOf cfg).${n}.outPath != raw.${n}.outPath) == wrapped) ns;
  # The nixGL wrap contract applies to the wrapped examples only; brave's wrap is the graphics
  # helper, asserted separately below on both hosts.
  nonBrave = lib.filter (n: n != "brave") names;
in
  suite "wrap" [
    # Both disable paths are asserted, so the identity check cannot pass vacuously: hm-nixgl
    # leaves packages null on a NixOS host, and Home Manager's wrapper is a no-op on null.
    (ck "hm-nixgl leaves nixGL packages null on a NixOS host"
      (isNull nixosHost.targets.genericLinux.nixGL.packages))

    (ck "hm-nixgl sets nixGL packages on a non-NixOS host"
      (!isNull standalone.targets.genericLinux.nixGL.packages))

    # modules/defaults/home-manager.nix declares lib.nixGL.wrapGpu unconditionally so every
    # consumer can call it; here it must be identity.
    (ck "wrapGpu is identity on a NixOS host"
      (lib.all (n: (nixosHost.lib.nixGL.wrapGpu raw.${n}).outPath == raw.${n}.outPath) names))

    (ck "every wrapped package is used unwrapped on a NixOS host" (side nixosHost false nonBrave))

    # The wrapping branch must produce a different derivation and keep the package's identity,
    # or the program options would read resources from a path that does not exist.
    (ck "wrapGpu returns a distinct derivation on a non-NixOS host"
      (lib.all (n: (standalone.lib.nixGL.wrapGpu raw.${n}).outPath != raw.${n}.outPath) names))

    # zed + ghostty still nixGL-wrap. Asserted per feature so the branch is a real check.
    (ck "zed and ghostty are wrapped on a non-NixOS host"
      (lib.all (n: (pkgOf standalone).${n}.outPath != raw.${n}.outPath) ["zed" "ghostty"]))

    # hm-brave opts out of nixGL; its package is the exact graphics-wrapped artifact on both
    # hosts (the helper is host-independent). If a nixGL wrap were ever composed back in, the
    # outPath would differ from this.
    (ck "hm-brave is graphics-wrapped, not nixGL-wrapped, on both hosts"
      ((pkgOf standalone).brave.outPath
        == (graphicsWith raw.brave).outPath
        && (pkgOf nixosHost).brave.outPath == (graphicsWith raw.brave).outPath))

    # The house helper must be Home Manager's wrapper, not a hardcoded one: it delegates to
    # lib.nixGL.wrap, which is the function Home Manager picks from defaultWrapper below.
    (ck "wrapGpu delegates to Home Manager's lib.nixGL.wrap"
      ((standalone.lib.nixGL.wrapGpu raw.ghostty).outPath
        == (standalone.lib.nixGL.wrap raw.ghostty).outPath))

    # The wrapper Home Manager uses must come from the host's option, not a hardcoded mesa, or a
    # host with an Nvidia GPU would run Intel's driver set. Only the option level is assertable on
    # this box: forcing an Nvidia wrapper fails, because nixGL's Nvidia wrapper reads the host's
    # driver version and gets null here (shortcut: the Nvidia branch is unverified until a host
    # with an Nvidia GPU runs the gate). lib.nixGL.wrap is what wrapGpu delegates to, and Home
    # Manager's own module picks wrappers.${defaultWrapper}.
    (ck "the wrapper follows the host's features.nixgl.wrapper"
      (nixosHost.targets.genericLinux.nixGL.defaultWrapper
        == "mesa"
        && standalone.targets.genericLinux.nixGL.defaultWrapper == "mesa"
        && nvidiaHost.targets.genericLinux.nixGL.defaultWrapper == "nvidiaPrime"
        && builtins.elem "nvidiaPrime" (lib.attrNames nvidiaHost.lib.nixGL.wrappers)))

    # The commandLineArgs override is an option value, so the branch is asserted as one: the
    # flag reaches programs.chromium and the overridden package keeps its identity. Wrapped vs
    # plain is carried by the checks above (zed/ghostty's package options are distinct here,
    # brave's is the graphics artifact on both sides), because a wrapper keeps pname and version -
    # cannot tell them apart, and reading finalPackage.outPath forces Home Manager's whole
    # chromium override chain (~300MB on top of Brave's dependency closure).
    (ck "programs.chromium applies the commandLineArgs override to the package"
      (lib.head standalone.programs.chromium.commandLineArgs
        == "--password-store=basic"
        && (finalBrave standalone).pname == raw.brave.pname
        && (finalBrave standalone).version == raw.brave.version))

    # On a NixOS host the override still fires, so wrapGpu must be identity on the *overridden*
    # derivation too: identity here means "no nixGL wrapper", not "no override".
    (ck "the override stays unwrapped on a NixOS host"
      (lib.head nixosHost.programs.chromium.commandLineArgs
        == "--password-store=basic"
        && (nixosHost.lib.nixGL.wrapGpu braveWithArgs).outPath == braveWithArgs.outPath))

    # Every bin entry is wrapped, so an override's flags reach the browser. The driver directory
    # and xdg-utils belong there whether or not flags are set, and with none --add-flags must not
    # appear at all. The quotes are the point: escapeShellArg keeps the flag one argument.
    (ck "brave's bin entries are always wrapped, and only carry flags when a module sets them"
      (lib.hasInfix "--add-flags '--password-store=basic'" (phaseText braveWithArgs)
        && lib.hasInfix "--prefix LD_LIBRARY_PATH" (phaseText raw.brave)
        && !lib.hasInfix "--add-flags" (phaseText raw.brave)))

    # Identity alone is not enough: a wrapper that copied bin/ghostty into an empty tree would
    # keep the pname and still resolve no resources at runtime.
    (ck "the wrapped Ghostty links the AppDir and execs its launcher through nixGL" launcherInAppDir)

    (ck "a wrapped package keeps its pname and version"
      (lib.all
        (n:
          (pkgOf standalone).${n}.pname
          == raw.${n}.pname
          && (pkgOf standalone).${n}.version == raw.${n}.version)
        names))

    # PATH contract: the program module installs its own package (programs.chromium adds
    # finalPackage, programs.zed-editor adds package), so the feature must not add a second
    # copy — the profile's bin dir needs one entry per program, on both sides.
    (ck "each wrapped package reaches home.packages exactly once"
      (lib.all
        (n: (occurrences standalone n == 1) && (occurrences nixosHost n == 1))
        featureNames))

    (ck "the features are on by default and drive their program options"
      (standalone.features.brave-browser.enable
        && standalone.features.zed-editor.enable
        && standalone.features.ghostty.enable
        && standalone.programs.chromium.enable
        && standalone.programs.zed-editor.enable
        && standalone.programs.ghostty.enable))
  ]
