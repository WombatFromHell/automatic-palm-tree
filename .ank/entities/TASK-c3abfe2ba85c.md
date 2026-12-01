---
id: TASK-c3abfe2ba85c
type: task
slug: njust-sweep-refuses-a-flag-that-takes-a-value-an
title: njust sweep refuses a flag that takes a value and still shares --sudo
created: 2026-12-01T21:08:21Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  Measured on main today: njust sweep --max forwards "--max" to all five steps, so the stub records it with no value on home-manager, nix-env, nix-collect-garbage and nix-store, and njust sweep -k 3 dies on the duration guard. sweep refuses a flag that takes a value, naming the flag, with no client call, and still fans out flags that take none: njust sweep -v 14d --sudo runs the five steps with duration 14d and forwards "-v" and "--sudo" to each. Asserted token by token in tests/njust.bats, that suite floor raised in tests/suite-ledger.txt, and bash tests/run.sh green.
verify: [gate]
method: diagnose
proof:
  - type: test
    ref: local/dbc1b8fe7262@a9d53f9
    tree: scope/0209ab02c186
    criteria: ebb4966272b1
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---

Measured on main (b7a747d): njust sweep --max forwards --max to every step, so the stub records
home-manager expire-generations --max, nix-env --delete-generations 14d --max, nix-collect-garbage
--delete-old --max and nix-store --optimise --max. njust sweep -k 3 dies on the duration guard
instead of cleaning. sweep fans flags to five clients whose flag grammars differ, so a flag with a
value means nothing there: the loop refuses it by name and points at the step recipe. Flags that
take no value (-v, --sudo, --dry-run) keep fanning out, and the bare token stays the duration.
