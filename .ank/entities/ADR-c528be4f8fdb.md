---
id: ADR-c528be4f8fdb
type: adr
slug: hm-pyroclast-vendor-from-the-pin-s-own-cargo-loc
title: "hm-pyroclast: vendor from the pin's own Cargo.lock (importCargoLock) -- no hand-kept cargoHash"
created: 2026-12-27T01:18:14Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/hm-pyroclast/_package.nix
constraint: |
  hm-pyroclast vendors from the pin's own Cargo.lock via cargoLock.lockFile -- vendor hashes derive from the lockfile, a rev bump carries them along, and no cargoHash is kept by hand.
amends: [ADR-d75132572ed2]
ratified: c4d0394ba6ba
anchor: 627ef7bfb157a8ddf8d70b54ae93cd5d4369a061
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-27T01:18:15Z
schema: 4
version: 2
---

# Context

ADR-d75132572ed2 recorded pyroclast's vendoring as a hand-kept cargoHash covering an empty
vendor set (its Consequences: "there is no [build-dependencies], so cargoHash covers an empty
vendor set"). That line is stale, and the mechanism it describes had already drifted once: the
hash was a literal in _package.nix that had to be bumped by hand whenever the frozen rev moved,
and it lagged the lockfile (sha256-5hI0... vs the lockfile's actual 1Z40T...).

# Decision

Vendor from the pin's own lockfile instead:

    cargoLock = { lockFile = "${tackPins.pyroclast}/Cargo.lock"; };

importCargoLock reads the lockfile at eval time and derives the vendor hashes from it, so a rev
bump carries them along and there is no second hash to keep in step with the frozen pin. tack's
pin schema rejects extra keys anyway, so nothing build-side can live in pins.toml.

# Evidence

- The lockfile at the frozen rev holds exactly one package, pyroclast 0.6.21, with zero
  dependencies: depPackages is empty, nothing is vendored.
- Evaluated the engine derivation with --option allow-import-from-derivation false: clean.
  tackPins.pyroclast is a literal fetchGit store path, so reading ${...}/Cargo.lock is a plain
  store read, not a derivation import.
- Full nh home switch passed; tests/run.sh gate all-ok (51s).

# Caveats that reopen the cargoHash question

- An upstream git dependency would need cargoLock.outputHashes (or allowBuiltinFetchGit).
- A repo-side `tack patch` would turn the lockFile into a derivation output, i.e. IFD; the
  package would then need cargoHash back.
