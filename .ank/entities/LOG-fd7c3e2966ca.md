---
id: LOG-fd7c3e2966ca
type: log
title: "Home Manager + VM still pass: gate green (tests/run.sh 36.5s) incl. tests/home.nix,"
created: 2026-11-29T02:49:10Z
author: josh@methyl-bazzite
scope:
  - tests/support.nix
  - tests/vm-fixture.nix
  - tests/vm-lib.bash
about: TASK-214c5c896cab
seq: 3
schema: 4
version: 1
---

 tests/configs.nix on 3 hosts, 'OK vm-fixture (8 checks)'. vm_build's rewritten expression verified at eval level: eval-config.nix + (import ./.tack).nixpkgs over tests/vm-shell.nix yields /nix/store/...-nixos-vm.drv, peak=737MB in a 1792MB scope. ponytail: the actual VM build is drive tier (ADR-5bec, opt-in) and was not run.
