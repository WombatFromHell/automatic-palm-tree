---
id: ADR-135ef333ba8e
type: adr
slug: a-feature-carries-no-updater-script-the-update-s
title: A feature carries no updater script; the update.sh symlink convention is gone
created: 2026-11-29T05:44:34Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/*/_package.nix
constraint: |
  A feature carries no updater script: its pin lives in .tack/pins.toml and its derivation reads tackPins, so no features/<name>/update.sh symlink exists to scaffold or refuse.
supersedes: ADR-122afec5b982
ratified: 1ad370614e74
anchor: ee8aac3540132bab62faed733f19b2c80e24bca4
verified:
  - by: josh@methyl-bazzite
    at: 2026-11-29T05:44:46Z
schema: 4
version: 2
---
