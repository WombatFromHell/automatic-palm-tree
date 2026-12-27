---
id: ADR-854b5aa8ce36
type: adr
slug: retire-the-deleted-hm-piweb-feature-contract
title: Retire the deleted hm-piweb feature contract
created: 2026-12-27T23:51:05Z
author: josh@methyl-bazzite
status: proposed
scope:
  - tests/pins.nix
constraint: |
  The deleted hm-piweb feature has no feature-specific contract; generic tack pin and eval-suite rules govern the remaining pins.
supersedes: ADR-f52f9a9add4c
schema: 4
version: 1
---

features/hm-piweb and tests/piweb.nix are absent, and the migration task is done. Preserve the generic pin contract in tests/pins.nix rather than keeping a feature-specific ADR for deleted code.
