---
id: ADR-0b73e2c65d4e
type: adr
slug: metadata-json-is-the-pin-contract-and-derivation
title: metadata.json is the pin contract and derivations read it through pinMeta
created: 2026-11-04T16:49:26Z
author: josh@methyl-bazzite
status: superseded
scope:
  - features/*/_package.nix
constraint: |
  A pinned derivation reads its metadata.json through the pinMeta package member and lib/pin-meta.nix (releaseAsset, gitSource, pinnedSystems); repo, kind, strategy, url ({repo} {version} {arch}), arches, version and hashes are the contract, and no feature may re-implement the template or the hash lookup.
ratified: f630624de90b
anchor: 52fb28caa3d853cf86d19afb9187e216b9e946fb
verified:
  - by: WombatFromHell@users.noreply.github.com
    at: 2026-11-04T18:06:15Z
  - by: josh@methyl-bazzite
    at: 2026-11-29T05:15:26Z
  - by: josh@methyl-bazzite
    at: 2026-11-29T05:15:46Z
schema: 4
version: 7
---

pinMeta is injected into every package set, so a derivation takes the contract like any build
dependency. pinnedSystems checks arches and hashes describe the same systems on every resolution,
so a malformed pin names the offending key instead of surfacing as an unrelated nixpkgs
platform error; meta.platforms is pinnedSystems pin.

arches is lazy on purpose: releaseAsset throws only when {arch} is in the template, which lets a
single-arch pin with no arches key (hm-tmux) still resolve.
