# nix-unit attributes for the pin contract in .tack: pins.toml declares how a pin is discovered,
# pins.lock.json carries the bytes it resolved, and a migrated derivation reads its source and
# version through the package-set member (`tackPins`). The resolver itself is tack's vendored
# code, so these attributes check this flake's own invariants — what the lock resolves, what the
# derivations read off it, and that no feature still holds a metadata.json pin.
let
  s = import ./support.nix;
  inherit (s) lib pins pinsToml featurePackage;
  # hm-brave takes `gpuVendor` as a required argument, so it is the one feature that cannot be
  # called with `{}`: it goes through support.nix's production-shaped call, the rest take nothing.
  featurePkg = n:
    if n == "brave"
    then s.rawFeaturePkgs.brave
    else featurePackage n;

  # The lock's own JSON: the resolver reads it the same way, so the archive bytes it hands a
  # derivation are checked against the declaration that produced them, not against a re-fetch.
  lock = builtins.fromJSON (builtins.readFile ../.tack/pins.lock.json);
  # A cache published against an input's own nixpkgs is why that input must not follow ours:
  # following ours changes the derivation hash and the cache stops substituting. Pin -> registry
  # key, because the registry key names the publisher, not the pin.
  cacheFed = {
    kait2en = "kait2en";
    niri-spicy = "wombatfromhell";
    nix-cachyos-kernel = "cachyosKernels";
    tack = "tack";
  };
  inherit (import ../modules/cache-registry.nix) registry;

  features = builtins.attrNames (builtins.readDir ../features);

  # A frozen pin has no tag to read, so the lock reports a rev and no version; a tag-discovered
  # pin reports a version. Either is the value its derivation uses as `version`.
  lockVersion = n: pins._meta.${n}.version or pins._meta.${n}.rev;

  # Pins whose derivation this suite forces, plus the ones tests/dsh.nix owns.
  # Discovered, not listed: a feature with a _package.nix whose pin name (the dir minus its
  # hm-/nixos- prefix) exists in pins._meta is pinned. `migrated` and `assetPins` derive from
  # that set, so a new pinned feature gains coverage by default; the exceptions below are the
  # features whose version/platform check lives in their own suite.
  pinOf = f: lib.removePrefix "hm-" (lib.removePrefix "nixos-" f);
  pinnedPins =
    lib.map pinOf
    (lib.filter
      (f: builtins.pathExists ../features/${f}/_package.nix && builtins.hasAttr (pinOf f) pins._meta)
      features);
  # dsh's version is asserted in tests/dsh.nix, pyroclast's, valinor's and radiance's in their
  # own suites (the last three take callPackage args the bare package set cannot supply).
  migrated = lib.filter (p: !lib.elem p ["dsh" "pyroclast" "valinor" "radiance"]) pinnedPins;
  # Fixed-type assets only; valinor's platform is pinnedAssetPlatform and its version check
  # lives in tests/valinor.nix, so it is not part of the one-platform sweep here.
  assetPins =
    lib.filter
    (p: (pinsToml.inputs.${p}.type or null) == "fixed" && p != "valinor")
    pinnedPins;
  # Brave ships one release as three pins, so every Brave attribute reads the same three names.
  # The build-mode pins, derived from the declaration rather than listed.
  buildModePins =
    lib.filter (n: (pinsToml.inputs.${n}.fetch_mode or null) == "build") (builtins.attrNames pinsToml.inputs);
  bravePins = ["brave" "brave-checksum" "brave-checksum-asc"];

  # A fixed pin's bytes are one sha256 the fetch verifies, so the assertion is the shape: a value
  # here would be a receipt of the last bump, not a check of the next one.
  sriHash = h: builtins.match "sha256-[A-Za-z0-9+/]{43}=" h != null;

  # The url the lock resolved has to be the asset pins.toml declares for the version it resolved.
  assetUrlNamesVersion = n:
    lib.replaceStrings
    ["{version}"]
    [pins._meta.${n}.version]
    pinsToml.inputs.${n}.url
    == lock.${n}.url;
in {
  # Every pin moved to .tack, so the route it replaced is gone everywhere: no metadata.json for a
  # metadata reader to find, no update.sh symlink for an updater to move. A feature that gains a
  # pin gains a pins.toml entry, not a per-feature script. Rev-frozen pins are no
  # exception: a base bump is a hand decision (confirm all 5 patches still apply to the new base),
  # never a scripted move.
  testNoFeatureHoldsAMetadataPinOrUpdaterSymlink = {
    expr =
      lib.all
      (f: !(builtins.pathExists ../features/${f}/metadata.json) && !(builtins.pathExists ../features/${f}/update.sh))
      features;
    expected = true;
  };

  # `frozen` must name the rev the lock actually resolved: a freeze that drifted silently
  # re-points the derivation at a tree the declared url never fetched. A pin without `frozen`
  # follows its url (a branch or a tag), so the lock's rev is whatever it resolved and nothing in
  # pins.toml declares it -- `tack look` is what reports that pin's drift.
  testEveryFrozenPinNamesTheRevTheLockResolved = {
    expr =
      lib.all
      (n: pinsToml.inputs.${n}.frozen == pins._meta.${n}.rev)
      (builtins.attrNames (lib.filterAttrs (_: p: p ? frozen) pinsToml.inputs));
    expected = true;
  };
  # fetch_mode only means anything on a fetch pin -- a fixed pin resolves a known output, so a pin
  # declaring fetch_mode without type = "fetch" is a declaration the resolver cannot honour. dsh and
  # pi-web used to restate this in their own suites; here it covers every pin that declares it.
  testFetchModeIsDeclaredOnlyOnFetchPins = {
    expr =
      lib.all
      (n: pinsToml.inputs.${n}.type == "fetch")
      (builtins.attrNames (lib.filterAttrs (_: p: p ? fetch_mode) pinsToml.inputs));
    expected = true;
  };
  # A build-mode pin is the archive unpacked by the resolver's `builtin:unpack-channel`, which
  # nests the tree under `$out/source` and hands out that nested path. So `archive.outHash` is the
  # hash of the nested tree and can never equal the flat `narHash` that fetchTree reports: a lock
  # that copied narHash into outHash names a store path whose `source` half does not exist, and the
  # derivation dies in unpackPhase with "do not know how to unpack". dsh is now a fixed release
  # asset, so tmux is the remaining build-mode pin; a second one with a fresh lock would pass this
  # gate while still pointing at nothing.
  testBuildModePinsRecordTheNestedArchiveTree = {
    expr =
      map
      (n: let
        a = lock.${n}.archive or null;
      in {
        nested = a != null && a.outHash != lock.${n}.narHash;
        buildMode = pinsToml.inputs.${n}.fetch_mode or null == "build";
      })
      # Derived from the declaration, so a second build-mode pin is covered the day it lands
      # instead of passing silently against a hardcoded list.
      buildModePins;
    expected = lib.replicate (lib.length buildModePins) {
      nested = true;
      buildMode = true;
    };
  };
  # The cache-fed pins are exactly the pins that opt out of the global follow, and every one of
  # them still names its cache: an opt-out nobody funds is a second nixpkgs instance for nothing,
  # and a cache whose pin follows ours substitutes nothing.
  testCacheFedPinsAreTheOnlyPinsOptingOutOfTheGlobalFollow = {
    expr = {
      optedOut =
        lib.filter
        (n: lib.elem "nixpkgs" (pinsToml.inputs.${n}.exclude_follow or []))
        (builtins.attrNames pinsToml.inputs);
      cachesExist =
        lib.all
        (n: builtins.hasAttr cacheFed.${n} registry)
        (lib.attrNames cacheFed);
    };
    expected = {
      optedOut = lib.attrNames cacheFed;
      cachesExist = true;
    };
  };

  # The global rule maps the name `nixpkgs` onto our own pin at every depth; the two inputs on the
  # unstable channel override it, and none of those inputs publishes a cache against ours. The pins
  # that opt out are the ones publishing a cache built against their own nixpkgs; xilo is not among
  # them any more -- nothing builds it, it ships the release asset.
  testFollowPolicyMapsNixpkgsAndTheUnstableInputsOverrideIt = {
    expr = {
      global = pinsToml.all_follow.nixpkgs or null;
      unstable =
        lib.filter
        (n: (pinsToml.inputs.${n}.follows or {}).nixpkgs or null == "nixpkgs-unstable")
        (builtins.attrNames pinsToml.inputs);
    };
    expected = {
      global = "nixpkgs";
      unstable = [];
    };
  };

  # Version comes off the lock, read through the package set the way production reads it. Only
  # `drvAttrs.version` is forced, because forcing `outPath` would fetch the asset behind the pin
  # (tests/ank.nix is the same reasoning).
  testMigratedDerivationsReadTheirVersionFromTheLock = {
    expr = map (n: (featurePkg n).drvAttrs.version) migrated;
    expected = map lockVersion migrated;
  };

  # The asset url carries the architecture as a literal, so the derivation has to say which system
  # it built for: `meta.platforms` is what nixpkgs refuses a mismatched host on.
  testPinnedAssetDerivationsDeclareOnePlatform = {
    expr = map (n: (featurePkg n).meta.platforms) assetPins;
    expected = lib.replicate (lib.length assetPins) ["x86_64-linux"];
  };

  # Brave's release assets are three pins, so they have to move together: a deb from one release
  # checked against another release's checksum is exactly the failure the pin records replace.
  testBravePinsAgreeOnOneVersion = {
    expr = lib.unique (map (n: pins._meta.${n}.version) bravePins);
    expected = [pins._meta.brave.version];
  };

  # The bytes the lock pins are the bytes Brave publishes: the deb hash, and the published checksum
  # What the three pins must always hold, whatever release they resolved to: each carries its own
  # bytes, the deb's hash is never reused as the checksum's or the signature's, and the url the lock
  # resolved is the asset pins.toml declares for that version. The bytes themselves are proven by the
  # fetch and by verify.sh on every build, not by a literal here.
  testBravePinsResolveTheDeclaredAssetWithTheirOwnBytes = {
    expr = {
      bytes = lib.all sriHash (map (n: pins._meta.${n}.sha256) bravePins);
      distinct = lib.length (lib.unique (map (n: pins._meta.${n}.sha256) bravePins)) == 3;
      declaredUrl = lib.all assetUrlNamesVersion bravePins;
    };
    expected = {
      bytes = true;
      distinct = true;
      declaredUrl = true;
    };
  };

  # Brave is a `latest` pin, so pins.toml names the asset template and the tag shape and must not
  # freeze it: `tack update` moves all three pins together.
  testBravePinsAreDeclaredAsTaggedReleaseAssets = {
    expr = let
      baseUrl = "https://github.com/brave/brave-browser/releases/download/v{version}/";
      entries = map (n: pinsToml.inputs.${n}) bravePins;
      urls = map (e: e.url) entries;
    in {
      # One shared template: every asset is the same release directory, differing only in
      # suffix. A literal triple would break on a suffix rename; the template is the contract.
      sharedTemplate = lib.all (u: lib.hasPrefix baseUrl u) urls;
      suffixes =
        lib.sort (a: b: a < b) (map (u: lib.removePrefix baseUrl u) urls)
        == lib.sort (a: b: a < b) [
          "brave-browser_{version}_amd64.deb"
          "brave-browser_{version}_amd64.deb.sha256"
          "brave-browser_{version}_amd64.deb.sha256.asc"
        ];
      uniform =
        lib.all (e: e.tag == "v{version}" && e.type == "fixed" && (e.frozen or null) == null) entries;
    };
    expected = {
      sharedTemplate = true;
      suffixes = true;
      uniform = true;
    };
  };

  # mermaid publishes the npm bundle, not a git tag or a GitHub release for that version (its tags
  # stop at v11.0.0), so this pin has no tag channel: pins.toml names the jsdelivr url literally and
  # the lock carries the bytes. unpack = "file" makes the pin the bundle itself, not a tree.
  testMermaidPinIsTheLiteralBundleThePreviewLoads = {
    expr = {
      literalUrl = !lib.hasInfix "{version}" pinsToml.inputs.mermaid.url;
      tinyBundle =
        lib.hasInfix "/npm/" pinsToml.inputs.mermaid.url
        && lib.hasInfix "/dist/mermaid.tiny.js" pinsToml.inputs.mermaid.url;
      carriesBytes = sriHash pins._meta.mermaid.sha256;
      unpackIsFile = pins._meta.mermaid.unpack == "file";
    };
    expected = {
      literalUrl = true;
      tinyBundle = true;
      carriesBytes = true;
      unpackIsFile = true;
    };
  };

  # The signature proof takes store paths now: the pinned checksum and its signature come from
  # .tack, so the build no longer reads repo files that stayed in sync only while updater.sh owned
  # the pin. splitString, not hasInfix: Nix refuses a store path inside a regex pattern.
  testBraveVerifyTakesPinnedStorePaths = {
    expr = let
      verify = (featurePkg "brave").drvAttrs.verifyPhase;
      words = lib.splitString " " verify;
    in {
      # fetchFixed resolves to a store path, not a derivation, so these coerce.
      namesChecksum = lib.elem (toString pins.brave-checksum) words;
      namesSignature = lib.elem (toString pins.brave-checksum-asc) words;
      # The keyring reaches verify.sh as a store path, whose basename is joined by a hyphen
      # (`<hash>-checksums-key.asc`). A working-tree path would end in `/checksums-key.asc`, which
      # is what the pin replaced -- so the hyphen is the proof, not a cosmetic detail.
      namesKeyring = lib.any (w: lib.hasSuffix "-checksums-key.asc" w) words;
      # The fingerprints are a literal beside the pin, not a field of a metadata record.
      namesFingerprint = lib.elem "10A714FCA3C829A605E686A5C479D18E038EAF42" words;
    };
    expected = {
      namesChecksum = true;
      namesSignature = true;
      namesKeyring = true;
      namesFingerprint = true;
    };
  };
}
