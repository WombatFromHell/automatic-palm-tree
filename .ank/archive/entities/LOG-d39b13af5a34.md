---
id: LOG-d39b13af5a34
type: log
title: "the gate is red on tests/suite.nix, not on this slice: the three Brave pin attributes fail because"
created: 2026-12-01T19:49:23Z
author: josh@methyl-bazzite
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
about: TASK-b5bfbbd3d2a2
seq: 1
schema: 4
version: 1
---

 ab3f1a9 bumped .tack/pins.lock.json to 1.100.59 and left tests/pins.nix asserting 1.100.58 and its bytes. Verified pre-existing -- the same three fail on a clean HEAD. Recorded as its own task; xilo-push's own tier (stub bats, 367 passed / 629 assertions, floors ok) is green.
