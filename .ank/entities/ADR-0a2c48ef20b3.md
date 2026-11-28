---
id: ADR-0a2c48ef20b3
type: adr
slug: pins-travel-through-metadata-json-or-tack-never
title: pins travel through metadata.json or tack, never both for one feature
created: 2026-11-28T18:07:45Z
author: josh@methyl-bazzite
status: superseded
scope:
  - .tack/pins.toml
  - .tack/pins.lock.json
  - .tack/default.nix
  - lib/default.nix
  - features/*/_package.nix
constraint: |
  -
ratified: 201363ef8eba
anchor: 0536c922b19b60f736ef7797a9675e6b00502b6a
verified:
  - by: josh@methyl-bazzite
    at: 2026-11-28T23:58:52Z
schema: 4
version: 3
---

A pinned feature reads its pin through exactly one route. A metadata-backed feature reads metadata.json through the pinMeta member and lib/pin-meta.nix (ADR-0b73e2c65d4e); a migrated feature reads .tack/pins.toml and .tack/pins.lock.json through the vendored resolver, injected into the package set as tackPins, and keeps neither metadata.json nor features/<name>/update.sh. A feature must not carry both records, because two pin files for one tree can drift and the gate cannot tell which one the derivation honoured.
The resolver is tack-generated and vendored under .tack/; pins whose asset URL template, per-system arches, depsHashes or signing key the schema cannot express keep a metadata.json until .tack/default.nix is owned (S4b).
