---
id: LOG-94f47cb5d9e7
type: log
title: "dropped graphics.wrap: the symlinkJoin wrapper sugar had no caller and no test, and its"
created: 2026-12-21T21:20:49Z
author: josh@methyl-bazzite
scope:
  - lib/graphics.nix
  - lib/host-options.nix
  - features/hm-brave/home.nix
about: ADR-fb38658188dd
seq: 1
schema: 4
version: 1
---

 pname/version preservation existed only to defend the base-vs-wrapper identity invariant that the composition removal ended. makeWrapperArgs is the whole surface now.
