---
id: ADR-e83e0af5e752
type: adr
slug: a-pinned-asset-derivation-declares-the-system-it
title: A pinned asset derivation declares the system its asset was published for
created: 2026-11-29T23:55:39Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/*/_package.nix
  - modules/packages/pinned-release.nix
  - tests/pins.nix
constraint: |
  A pinned derivation whose release asset names an architecture declares meta.platforms as the system that asset was published for, so nixpkgs refuses a mismatched host rather than building a foreign binary.
enforced_by:
  - tests/pins.nix#testPinnedAssetDerivationsDeclareOnePlatform
supersedes: ADR-0b73e2c65d4e
ratified: 6fb3e4eec29c
anchor: 2342333b68547b127c2ffd4b39768c26581ffa66
verified:
  - by: josh@methyl-bazzite
    at: 2026-11-29T23:57:53Z
schema: 4
version: 2
---

ADR-0b73e2c65d4e names a contract that is no longer in the tree: `lib/pin-meta.nix`, `releaseAsset`,
`gitSource`, `pinnedSystems`, and the metadata.json fields `kind`, `strategy`, `arches` and `hashes`.
Checked, not assumed:

- `lib/pin-meta.nix` does not exist; no file in the repo defines `releaseAsset`, `gitSource` or
  `pinnedSystems`.
- `.tack/pins.toml` has no `arches` or `hashes` key (0 occurrences); the records carry `url`, `tag` and
  `fetch_mode`, and the lock carries `rev`/`narHash`.
- No `features/*/metadata.json` remains, and `kind`/`strategy` were retired by ADR-f803dfe08a11.
- `pinMeta` still exists, but as tack's own resolver (`.tack/default.nix`), injected into the package
  set as `tackPins._meta`, which is what the 10 pinned `_package.nix` files read.

ADR-181df59203c4 already states the surviving pin route ("every pinned feature takes its version and
asset hash from .tack/pins.toml and .tack/pins.lock.json"), and ADR-e2ab6999f0a1 publishes a rule once,
so this ADR does not restate it. It carries only the clause that died with `pinnedSystems` and is bound
to nothing else in the corpus: a pinned asset derivation has to declare the system the asset was built
for.

That clause is live and mechanically held. `tests/pins.nix#testPinnedAssetDerivationsDeclareOnePlatform`
asserts `meta.platforms` equals `["x86_64-linux"]` for every asset pin, and its own comment records that
this replaced metadata.json's `arches`/`hashes`. Nine shipped derivations state it literally
(`hm-ank`, `hm-xilo`, `hm-yazi`, `hm-pibolt`, `hm-dsh`, `hm-brave`, `hm-ghostty`, `hm-zed`,
`hm-piweb`), and `modules/packages/pinned-release.nix` defaults `systems` to
`[stdenv.hostPlatform.system]` while both callers pass the asset's system explicitly.

Deriving it from the host platform instead of stating it is the failure this rule prevents: an x86_64
musl asset would then evaluate on a mismatched host and produce a binary that cannot run, instead of
nixpkgs refusing the platform. That is why Phase 7's helper takes `systems` rather than `platforms` --
`platforms` is stdenv's own cross-config argument and `callPackage` collides with it.

Supersede rather than edit: an accepted constraint's text is ratified under a tag, so rewriting it in
place would silently re-ratify a decision nobody reviewed. A superseding entry retires the stale copy in
the open and leaves ADR-181df59203c4 accepted and binding.
