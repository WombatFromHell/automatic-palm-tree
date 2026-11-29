---
id: TASK-214c5c896cab
type: task
slug: move-the-test-readers-off-flake-inputs-onto-tack
title: Move the test readers off flake.inputs onto tack records
created: 2026-11-29T02:10:30Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/support.nix
  - tests/vm-fixture.nix
  - tests/vm-lib.bash
blocked_by: [TASK-d46efcc70be5]
done_criteria: |
  no test reads builtins.getFlake(...).inputs; the Home Manager and VM tests still pass against the tack records
criteria_by: creator
verify: [gate]
proof:
  - type: test
    ref: local/4ff96eb4a7e6@41cca77
    tree: scope/8a4efd696b25
    criteria: cd797e62976a
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---
