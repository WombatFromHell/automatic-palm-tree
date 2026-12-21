---
id: LOG-fd2ff715709c
type: log
title: "S5: stale ADR-9d68080282c2 -> ADR-9fd8be7c1555 in DESIGN.md, builders.nix, wrap.nix, home.nix,"
created: 2026-12-21T16:28:04Z
author: josh@methyl-bazzite
scope:
  - lib/graphics.nix
  - lib/host-options.nix
  - features/hm-brave/home.nix
about: TASK-98d86160c2d1
seq: 6
schema: 4
version: 1
---

 ledger; NOTES.md says scrubbedXdgUtils; the lib header no longer claims non-NixOS only. Gate: eval tier green (1080 assertions, 115 checks, 292 attrs); brave-layout build blocked by an upstream brave .asc hash mismatch, proven input-free and tree-independent
