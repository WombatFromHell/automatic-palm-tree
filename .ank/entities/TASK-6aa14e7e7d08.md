---
id: TASK-6aa14e7e7d08
type: task
slug: tack-migration-for-the-three-hard-pins-hm-dsh-hm
title: "tack migration for the three hard pins: hm-dsh, hm-piweb, hm-brave"
created: 2026-11-28T22:57:59Z
author: josh@methyl-bazzite
status: done
scope:
  - .tack/pins.toml
  - .tack/pins.lock.json
  - features/hm-dsh/_package.nix
  - features/hm-dsh/metadata.json
  - features/hm-dsh/update.sh
  - features/hm-piweb/_package.nix
  - features/hm-piweb/metadata.json
  - features/hm-piweb/update.sh
  - features/hm-brave/_package.nix
  - features/hm-brave/verify.sh
  - features/hm-brave/metadata.json
  - features/hm-brave/update.sh
  - tests/pins.nix
  - tests/suite-ledger.txt
  - tests/run.sh
  - tests/dsh.nix
  - update-all.sh
blocked_by: []
done_criteria: |
  hm-dsh, hm-piweb and hm-brave take their pin from .tack and hold no metadata.json or update.sh of their own: dsh and pi-web come from frozen fetch pins with fetch_mode = build, each keeping its dependency-cache hash as a literal beside the pin (fetchPnpmDeps hash, npmDepsHash), and dsh's fork fix stays stdenv.patches in its derivation because tack's patches field resolves through fetchPatched and needs tack materialize. Brave's .deb plus its .sha256 and .sha256.asc come from fixed pins whose builtin:fetchurl derivations download at build time, so verifying a config fetches nothing; verify.sh takes store paths for the checksum and its signature instead of repo files, keeps the vendored keyring, and still refuses a signer outside the pinned fingerprints, which stay a literal. .tack/default.nix keeps its tack-managed line -- no owned resolver, no field tack does not define -- and lib/updater.sh, lib/pin-meta.nix and the five unmigrated features stay until ADR-181df59203c4 is accepted and its three amendments land. The gate is green with tests/pins.nix, tests/run.sh and tests/suite-ledger.txt updated.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/8a91e21e1d2d@22b4b16
    tree: scope/785a0949b174
    criteria: 03cd0242d911
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 6
---

Blocked on human acts, not on this task's own work: an accepted ADR still enforces the shared
update.sh symlink per pin (tests/pins.nix#testEveryUpdateShIsTheSharedSymlink, cited by
ADR-ad5b5422835f and ADR-f52f9a9add4c), so deleting these three symlinks before
ADR-181df59203c4 is accepted and those two plus ADR-033d36248583 are amended is a corpus fault.
blocked_by takes task ids, so the dependency is stated here rather than declared.

The workaround needs no new schema, no owned resolver and no new file. Fixed pins resolve through
derivation { builder = "builtin:fetchurl"; outputHash = ... } (.tack/default.nix:460-478), so an
asset pin downloads at build time and hash-checks, exactly as pinMeta.releaseAsset does today.
tag + tags_from on a fixed pin is declarative version discovery, and tack hashes the asset's own
checksum and .asc as pins of their own. Verified against the real release: brave locked
[1.100.59] with sha256-7/KSV8VpdKeddKqMFo1QYlV9o2wMgsjCQS3nD9yxeGE=, whose published signed
checksum hex equals it, and gpg --verify against the vendored key exits 0 with fingerprint
B840 1070 20F8 BED8 3CF7 696D EDC0 814C 91A8 144D.

What tack cannot express stays as three literals next to the pin, not metadata: fetchPnpmDeps hash
(dsh), npmDepsHash (pi-web), pinned key fingerprints (brave). A stale one fails its own build
loudly and names the value to recompute, which is today's behaviour when depsHashes is cleared.
pinnedSystems' guard clauses go: a missing pin throws in tack's resolver.
