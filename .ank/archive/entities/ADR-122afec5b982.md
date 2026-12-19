---
id: ADR-122afec5b982
type: adr
slug: features-name-update-sh-is-a-symlink-to-lib-upda
title: features/<name>/update.sh is a symlink to lib/updater.sh
created: 2026-11-04T16:49:26Z
author: josh@methyl-bazzite
status: superseded
scope:
  - features/*/_package.nix
constraint: |
  Every feature updater is a symlink to lib/updater.sh, scaffolded by lib/updater.sh --install features/<name>; update-all.sh refuses a copy, because a copy runs fine and then drifts silently from the shared updater.
ratified: a1c2ef18327e
anchor: 9e3b45e7365b22bbebf953fd1d710a2a5da09269
verified:
  - by: WombatFromHell@users.noreply.github.com
    at: 2026-11-04T18:06:15Z
  - by: josh@methyl-bazzite
    at: 2026-11-29T05:44:32Z
  - by: josh@methyl-bazzite
    at: 2026-11-29T05:44:33Z
schema: 4
version: 6
---

The CLI contract is identical for every feature: no arg updates to latest and verifies a "none"
pin, --check exits 0 when current and 1 when an update is available or the pin moved, <ref> pins
explicitly and refreshes hashes. All feature-specific config lives in metadata.json.

Prefetch happens before metadata.json is written, so a failed fetch leaves the pin intact;
meta_set rewrites through a temp file. tests/pins.nix pins the symlink itself.
