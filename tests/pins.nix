# nix-unit attributes for the pin metadata contract in lib/pin-meta.nix.
#
# lib/pin-meta.nix expands the release-asset URL template in Nix; lib/updater.sh render_url
# expands the same template in bash. The two cannot share code across runtimes, so these
# attributes pin the CONTRACT both sides implement: the token set, and the fact that expanding a
# real pin leaves nothing unresolved. Byte-identical output of the two expanders is gated by
# tests/run.sh, which expands every features/*/metadata.json x pinned system through both sides
# and diffs them.
let
  s = import ./support.nix;
  inherit (s) lib;
  pinMeta = import ../lib/pin-meta.nix {inherit lib;};

  # The pilot pin migrated to tack. This is the vendored resolver the flake ships, read the same
  # way a derivation reads it through the package set.
  tackPins = import ../.tack;
  pinsToml = builtins.fromTOML (builtins.readFile ../.tack/pins.toml);

  # What features/hm-tmux/metadata.json carried before the pin moved. The pilot's proof is that
  # tack resolved the same tree: the version it read off the tag and the nar hash byte-for-byte.
  tmuxMigration = {
    version = "3.8";
    narHash = "sha256-pv2wlr3coo+E0pfpb58giJJQn9PGgMFqtVA6nk+9JdE=";
  };
  features = builtins.attrNames (builtins.readDir ../features);
  pinned = lib.filter (f: builtins.pathExists ../features/${f}/metadata.json) features;

  pin = f: builtins.fromJSON (builtins.readFile ../features/${f}/metadata.json);

  # Every token the template uses, as `{name}`. splitString rather than a regex:
  # builtins.match rejects `{` escapes and only ever returns the first capture.
  tokens = url:
    lib.filter (t: t != "")
    (map (chunk: builtins.head (lib.splitString "}" chunk)) (builtins.tail (lib.splitString "{" url)));

  # `"arches": null` is a shape lib/pin-meta.nix cannot use — `pin.arches or {}` only fires on a
  # missing key, so a present null reaches attrNames and throws at eval. bash's
  # `jq '.arches[$s] // ""'` would silently render an empty token instead.
  fixturePin = file: builtins.fromJSON (builtins.readFile ./fixtures/${file});
in {
  testMetadataBackedFeaturesAreDiscovered = {
    expr = pinned != [];
    expected = true;
  };
  # {repo} {version} {arch} is the whole vocabulary; a new token means lib/updater.sh
  # render_url silently leaves it in the URL it fetches.
  testTemplatesUseOnlyTheTokensBothExpandersKnow = {
    expr = lib.all (f:
      lib.all (t: lib.elem t ["repo" "version" "arch"]) (tokens (pin f).url))
    pinned;
    expected = true;
  };
  # lib/pin-meta.nix releaseAsset must resolve every pinned system with no leftovers.
  testEveryPinExpandsToAResolvedUrlForEveryPinnedSystem = {
    expr = lib.all (f:
      lib.all (system: let
        asset = pinMeta.releaseAsset (pin f) system;
      in
        (lib.hasPrefix "https://" asset.url) && (!(lib.elem "{" (lib.splitString "" asset.url))))
      (pinMeta.pinnedSystems (pin f)))
    pinned;
    expected = true;
  };
  testArchesIsAbsentOrASet = {
    expr = lib.all (f: lib.isAttrs ((pin f).arches or {})) pinned;
    expected = true;
  };

  # The migrated pin must resolve to the release metadata.json pinned, or the derivation would
  # build a different tree while the gate stayed green.
  testTackPilotCarriesTheVersionAndHashItReplaced = {
    expr = {inherit (tackPins._meta.tmux) version narHash;};
    expected = tmuxMigration;
  };

  # metadata.json carried strategy = "none", so an ordinary update never moved the pin. tack
  # freezes by rev in pins.toml, and the freeze has to name the rev the lock actually resolved.
  testTackPilotStaysFrozenAtTheLockedRev = {
    expr =
      (builtins.fromTOML (builtins.readFile ../.tack/pins.toml)).inputs.tmux.frozen
      == tackPins._meta.tmux.rev;
    expected = true;
  };

  # The derivation reads its source and version through the package set member, the way it read
  # pinMeta. Version comes off the lock, so no metadata.json is left to read.
  testTackPilotDerivationReadsTheResolver = {
    expr = (s.pkgs.callPackage ../features/hm-tmux/_package.nix {}).version;
    expected = "3.8";
  };

  # Every pin that moved to .tack leaves the metadata contract behind: no metadata.json for
  # lib/pin-meta.nix to read, no update.sh symlink for lib/updater.sh to move.
  testTackMigratedFeaturesHoldNoMetadataPin = {
    expr =
      lib.all
      (f: !(builtins.pathExists ../features/${f}/metadata.json) && !(builtins.pathExists ../features/${f}/update.sh))
      ["hm-tmux" "hm-dsh" "hm-piweb" "hm-brave"];
    expected = true;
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
      in
        {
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
    expr = (s.pkgs.callPackage ../features/hm-brave/_package.nix {}).version;
    expected = "1.100.58";
  };

  # The signature proof takes store paths now: the pinned checksum and its signature come from
  # .tack, so the build no longer reads repo files that stayed in sync only while updater.sh owned
  # the pin. splitString, not hasInfix: Nix refuses a store path inside a regex pattern.
  testBraveVerifyTakesPinnedStorePaths = {
    expr = let
      verify = (s.pkgs.callPackage ../features/hm-brave/_package.nix {}).drvAttrs.verifyPhase;
      words = lib.splitString " " verify;
    in
      {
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
  # features/<name>/update.sh is a symlink to lib/updater.sh. update-all.sh refuses a copy at
  # update time, but nothing gated the invariant, so a hand-copied script drifted silently
  # until its pin did. Absent (a feature with no pin) is fine; lib/updater.sh --install links
  # it. The key is quoted: `.update.sh` would walk `update` then `sh` and find nothing.
  testEveryUpdateShIsTheSharedSymlink = {
    expr =
      lib.all
      (f: let
        t = (builtins.readDir ../features/${f})."update.sh" or null;
      in
        t == null || t == "symlink")
      features;
    expected = true;
  };

  # --- what pinned metadata must reject (fixture metadata.json, nothing fetched) ---
  # A hash pinned for a system `arches` never declared is a key nobody can resolve an asset URL
  # for, so the boundary names both lists.
  testHashForUndeclaredArchThrows = {
    expr = pinMeta.pinnedSystems (fixturePin "pin-hash-only-arch.json");
    expectedError = {
      type = "ThrownError";
      msg = "pins 'aarch64-linux' in hashes but arches declares only";
    };
  };
  # A second architecture declared in `arches` with no hash must name that system, not surface
  # later as a platform error in nixpkgs.
  testSecondArchWithoutHashThrows = {
    expr = pinMeta.pinnedSystems (fixturePin "pin-two-arch.json");
    expectedError = {
      type = "ThrownError";
      msg = "declares 'aarch64-linux' in arches but no hash is pinned";
    };
  };
  # depsHashes is optional, but a pin that declares it must cover exactly the systems `hashes`
  # pins: a closure hash for a system with no source hash is a build nobody can fetch.
  testDepsHashesCoversExactlyThePinnedSystems = {
    expr = lib.all (f: let
      deps = (pin f).depsHashes or {};
    in
      deps == {} || (lib.attrNames deps) == (lib.attrNames (pin f).hashes))
    pinned;
    expected = true;
  };

  # lib/updater.sh update_to clears depsHashes when a pin moves. The cleared shape must name
  # the recompute at eval rather than surface as a fetchPnpmDeps hash mismatch mid-build.
  testClearedDepsHashNamesTheRecompute = {
    expr = pinMeta.depsHash (fixturePin "pin-deps-cleared.json") "x86_64-linux";
    expectedError = {
      type = "ThrownError";
      msg = "pins no dependency-closure hash for system 'x86_64-linux'";
    };
  };

  testDepsHashForUnpinnedSystemThrows = {
    expr = pinMeta.pinnedSystems (fixturePin "pin-deps-only-arch.json");
    expectedError = {
      type = "ThrownError";
      msg = "pins 'aarch64-linux' in depsHashes but hashes pins only";
    };
  };
}
