---
id: LOG-78dbd6129ad3
type: log
title: "S1 green: lib/graphics.nix is {pkgs, vendor ? amd} with a mesaVars/vendorVars table; the mesa arg"
created: 2026-12-21T16:28:00Z
author: josh@methyl-bazzite
scope:
  - lib/graphics.nix
  - lib/host-options.nix
  - features/hm-brave/home.nix
about: TASK-98d86160c2d1
seq: 2
schema: 4
version: 1
---

 is gone from the lib and from _package.nix, so both read pkgs.unstable.mesa
