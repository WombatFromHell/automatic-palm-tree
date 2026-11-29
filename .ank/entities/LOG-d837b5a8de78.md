---
id: LOG-d837b5a8de78
type: log
title: flake.nix declares no inputs attribute; outputs = { self } (outputs receives the inputs attrset —
created: 2026-11-29T02:46:08Z
author: josh@methyl-bazzite
scope:
  - flake.nix
  - lib/default.nix
  - lib/builders.nix
about: TASK-d46efcc70be5
seq: 2
schema: 4
version: 1
---

 outputs = self: bound {self = flake} and every reader coerced it); lib/default.nix gets inputs = import ../.tack, so flakePackages and specialArgs are built from tack records. Readers moved off flake.inputs: tests/support.nix (lib, pkgsSet, builders, fs) and tests/vm-fixture.nix + tests/vm-lib.bash (np). getFlake stays in tests/support.nix for flake.outputs only, which 5 suites read. tests/outputs.nix gains 2 checks (floor 11 -> 13). flake.lock is now 1 node (root) vs 10.
