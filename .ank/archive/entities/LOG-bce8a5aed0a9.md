---
id: LOG-bce8a5aed0a9
type: log
title: "cause: _deploy's one-value branch listed the flags nix build takes a value for but not"
created: 2026-12-01T21:15:44Z
author: josh@methyl-bazzite
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
about: TASK-d1b9f93f22f5
seq: 2
schema: 4
version: 1
---

 --system/--remote/--remote-store, so those fell through '--*)' and their value token was read as the target. Reproduced on the bats stub: os-build --system x86_64-linux methyl evaluated nixosConfigurations.methyl but recorded argv with '[--system]' bare and no value token. Red first: the new test failed on assert_call '\[--system\]\[x86_64-linux\]$' before the fix. Fix: the three names added to that branch, so the pair is consumed and the value can never become the target. Green: tests/njust.bats 100 tests, gate exit 0 with 372 passed / 667 assertions, floor 201 -> 211.
