---
id: LOG-8d0ec75d41d4
type: log
title: "S4: tests/runtime-libs.nix ties the wrapper's mesa pins to the package rpath's mesa; methyl"
created: 2026-12-21T16:28:04Z
author: josh@methyl-bazzite
scope:
  - lib/graphics.nix
  - lib/host-options.nix
  - features/hm-brave/home.nix
about: TASK-98d86160c2d1
seq: 5
schema: 4
version: 1
---

 declares gpuVendor = intel (unexercised: that host is not deployable yet)
