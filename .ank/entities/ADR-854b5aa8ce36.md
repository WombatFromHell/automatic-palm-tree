---
id: ADR-854b5aa8ce36
type: adr
slug: retire-the-deleted-hm-piweb-feature-contract
title: Retire the deleted hm-piweb feature contract
created: 2026-12-27T23:51:05Z
author: josh@methyl-bazzite
status: accepted
scope:
  - tests/pins.nix
constraint: |
  The deleted hm-piweb feature has no feature-specific contract; generic tack pin and eval-suite rules govern the remaining pins.
supersedes: ADR-f52f9a9add4c
ratified: 992c0dff5b3e
anchor: 707bbfa7713a5638efe23d306338f8d80a8e8b87
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-28T00:09:10Z
schema: 4
version: 2
---

features/hm-piweb and tests/piweb.nix are absent, and the migration task is done. Preserve the generic pin contract in tests/pins.nix rather than keeping a feature-specific ADR for deleted code.
