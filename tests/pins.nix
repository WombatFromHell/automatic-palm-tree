# nix-unit attributes for the pin contract in .tack: pins.toml declares how a pin is discovered,
# pins.lock.json carries the bytes it resolved, and a migrated derivation reads its source and
# version through the package-set member (`tackPins`). The resolver itself is tack's vendored
# code, so these attributes check this flake's own invariants — what the lock resolves, what the
# derivations read off it, and that no feature still holds a metadata.json pin.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  # The vendored tack resolver the flake ships, read the same way a derivation reads it through
  # the package set.
  tackPins = import ../.tack;
  pinsToml = builtins.fromTOML (builtins.readFile ../.tack/pins.toml);
  # A cache published against an input's own nixpkgs is why that input must not follow ours:
  # following ours changes the derivation hash and the cache stops substituting. Pin -> registry
  # key, because the registry key names the publisher, not the pin.
  cacheFed = {
    kait2en = "kait2en";
    niri-spicy = "wombatfromhell";
    nix-cachyos-kernel = "cachyosKernels";
    tack = "tack";
  };
  registry = (import ../modules/cache-registry.nix).registry;

  # What features/hm-tmux/metadata.json carried before the pin moved. The pilot's proof is that
  # tack resolved the same tree: the version it read off the tag and the nar hash byte-for-byte.
  tmuxMigration = {
    version = "3.8";
    narHash = "sha256-pv2wlr3coo+E0pfpb58giJJQn9PGgMFqtVA6nk+9JdE=";
  };

  features = builtins.attrNames (builtins.readDir ../features);

  # A frozen pin has no tag to read, so the lock reports a rev and no version; a tag-discovered
  # pin reports a version. Either is the value its derivation uses as `version`.
  lockVersion = n: tackPins._meta.${n}.version or tackPins._meta.${n}.rev;

  # Pins whose derivation this suite forces, plus the ones tests/dsh.nix and tests/piweb.nix own.
  migrated = ["tmux" "brave" "zed" "ghostty" "pibolt" "yazi" "ank"];

  # Every pin here is a x86_64 asset or a tree built for the one system the hosts run. The source
  # build (hm-tmux) is the exception: its platforms are the whole unix set, not a downloaded asset.
  assetPins = ["brave" "zed" "ghostty" "pibolt" "yazi" "ank"];
in {
  # The migrated pin must resolve to the release metadata.json pinned, or the derivation would
  # build a different tree while the gate stayed green.
  testTackPilotCarriesTheVersionAndHashItReplaced = {
    expr = {inherit (tackPins._meta.tmux) version narHash;};
    expected = tmuxMigration;
  };

  # Every pin moved to .tack, so the route it replaced is gone everywhere: no metadata.json for a
  # metadata reader to find, no update.sh symlink for an updater to move. A feature that gains a
  # pin gains a pins.toml entry, not a per-feature script.
  testNoFeatureHoldsAMetadataPinOrUpdaterSymlink = {
    expr =
      lib.all
      (f: !(builtins.pathExists ../features/${f}/metadata.json) && !(builtins.pathExists ../features/${f}/update.sh))
      features;
    expected = true;
  };

  # `frozen` must name the rev the lock actually resolved, and a pin that is not frozen must have
  # no rev in the lock: a freeze that drifted silently re-points the derivation at a tree the
  # declared url never fetched, and a moving pin that froze would stop `tack update` from working.
  testEveryFrozenPinNamesTheRevTheLockResolved = {
    expr =
      lib.all
      (n: (pinsToml.inputs.${n}.frozen or null) == (tackPins._meta.${n}.rev or null))
      (builtins.attrNames pinsToml.inputs);
    expected = true;
  };
  # The cache-fed pins are exactly the pins that opt out of the global follow, and every one of
  # them still names its cache: an opt-out nobody funds is a second nixpkgs instance for nothing,
  # and a cache whose pin follows ours substitutes nothing.
  testCacheFedPinsAreTheOnlyPinsOptingOutOfTheGlobalFollow = {
    expr = {
      optedOut = lib.filter
        (n: lib.elem "nixpkgs" (pinsToml.inputs.${n}.exclude_follow or []))
        (builtins.attrNames pinsToml.inputs);
      cachesExist = lib.all
        (n: builtins.hasAttr cacheFed.${n} registry)
        (lib.attrNames cacheFed);
    };
    expected = { optedOut = lib.attrNames cacheFed; cachesExist = true; };
  };

  # The global rule maps the name `nixpkgs` onto our own pin at every depth; the three inputs on
  # the unstable channel override it, and none of them is cache-fed.
  testFollowPolicyMapsNixpkgsAndTheUnstableInputsOverrideIt = {
    expr = {
      global = pinsToml.all_follow.nixpkgs or null;
      unstable = lib.filter
        (n: (pinsToml.inputs.${n}.follows or {}).nixpkgs or null == "nixpkgs-unstable")
        (builtins.attrNames pinsToml.inputs);
    };
    expected = { global = "nixpkgs"; unstable = [ "dcal" "nixgl" "xilo" ]; };
  };

  # Version comes off the lock, read through the package set the way production reads it, so no
  # metadata.json is left to keep the two in step. Only `drvAttrs.version` is forced: forcing
  # `outPath` would fetch the crate set behind Cargo.lock (tests/ank.nix is the same reasoning).
  testMigratedDerivationsReadTheirVersionFromTheLock = {
    expr = map (n: (pkgs.callPackage ../features/hm-${n}/_package.nix {}).drvAttrs.version) migrated;
    expected = map lockVersion migrated;
  };

  # The asset url carries the architecture as a literal, so the derivation has to say which system
  # it built for: `meta.platforms` is what nixpkgs refuses a mismatched host on. This replaces
  # metadata.json's `arches`/`hashes` lists, which named the systems per asset hash.
  testPinnedAssetDerivationsDeclareOnePlatform = {
    expr = map (n: (pkgs.callPackage ../features/hm-${n}/_package.nix {}).meta.platforms) assetPins;
    expected = lib.replicate (lib.length assetPins) ["x86_64-linux"];
  };

  # Brave's release assets are three pins, so they have to move together: a deb from one release
  # checked against another release's checksum is exactly the failure the pin records replace.
  testBravePinsAgreeOnOneVersion = {
    expr = map (n: tackPins._meta.${n}.version) ["brave" "brave-checksum" "brave-checksum-asc"];
    expected = ["1.100.58" "1.100.58" "1.100.58"];
  };

  # The bytes the lock pins are the bytes metadata.json and the vendored checksum files carried:
  # the deb hash, and the published checksum and its signature as their own fixed inputs.
  testBravePinsCarryTheBytesTheyReplaced = {
    expr = map (n: tackPins._meta.${n}.sha256) ["brave" "brave-checksum" "brave-checksum-asc"];
    expected = [
      "sha256-LZ0eZk79YDQ8dzJMg2vkAsvlfOElSZdVhN+n0HPxVqU="
      "sha256-hF6NRblxehpcBD1Hek0Bs1nxYZEpF7QgzKSkj/sfp3M="
      "sha256-7rdhN/7YOMJGEbZlvAZkYfCPoX1KzsteV5Fbrh9A0AM="
    ];
  };

  # Brave is a `latest` pin, so pins.toml names the asset template and the tag shape and must not
  # freeze it: `tack update` moves all three pins together.
  testBravePinsAreDeclaredAsTaggedReleaseAssets = {
    expr =
      map
      (n: let
        entry = pinsToml.inputs.${n};
      in {
        inherit (entry) url tag type;
        frozen = entry.frozen or null;
      })
      ["brave" "brave-checksum" "brave-checksum-asc"];
    expected = [
      {
        url = "https://github.com/brave/brave-browser/releases/download/v{version}/brave-browser_{version}_amd64.deb";
        tag = "v{version}";
        type = "fixed";
        frozen = null;
      }
      {
        url = "https://github.com/brave/brave-browser/releases/download/v{version}/brave-browser_{version}_amd64.deb.sha256";
        tag = "v{version}";
        type = "fixed";
        frozen = null;
      }
      {
        url = "https://github.com/brave/brave-browser/releases/download/v{version}/brave-browser_{version}_amd64.deb.sha256.asc";
        tag = "v{version}";
        type = "fixed";
        frozen = null;
      }
    ];
  };

  # Version comes off the lock, so no metadata.json is left to read.
  testBraveDerivationReadsTheResolver = {
    expr = (pkgs.callPackage ../features/hm-brave/_package.nix {}).version;
    expected = "1.100.58";
  };

  # The signature proof takes store paths now: the pinned checksum and its signature come from
  # .tack, so the build no longer reads repo files that stayed in sync only while updater.sh owned
  # the pin. splitString, not hasInfix: Nix refuses a store path inside a regex pattern.
  testBraveVerifyTakesPinnedStorePaths = {
    expr = let
      verify = (pkgs.callPackage ../features/hm-brave/_package.nix {}).drvAttrs.verifyPhase;
      words = lib.splitString " " verify;
    in {
      # fetchFixed resolves to a store path, not a derivation, so these coerce.
      namesChecksum = lib.elem (toString tackPins.brave-checksum) words;
      namesSignature = lib.elem (toString tackPins.brave-checksum-asc) words;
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
