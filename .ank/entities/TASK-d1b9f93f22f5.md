---
id: TASK-d1b9f93f22f5
type: task
slug: nix-build-s-system-remote-and-remote-store-keep
title: nix build's --system, --remote and --remote-store keep their value in _deploy
created: 2026-12-01T21:08:21Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  Measured on main today: njust os-build --system x86_64-linux --dry-run evaluates the attribute naming x86_64-linux and sends "--system" to the client with no value. _deploy pairs --system, --remote and --remote-store with the token after them, so njust os-build --system x86_64-linux methyl reaches the nix stub as the tokens "--system" and "x86_64-linux" and evaluates the attribute naming methyl, while njust os-build --system exits non-zero naming "--system" and calls no client. Asserted token by token in tests/njust.bats, that suite floor raised in tests/suite-ledger.txt, and bash tests/run.sh green.
verify: [gate]
method: diagnose
proof:
  - type: test
    ref: local/53f41e4ab767@6360ef0
    tree: scope/5390b9555cc0
    criteria: 40ffce39398c
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---

Measured on main (b7a747d): njust os-build --system x86_64-linux --dry-run evaluates
nixosConfigurations.x86_64-linux, because the flag's value is read as the target, and sends
--system to nix build bare. _deploy's one-value branch lists --out-link, --profile, --eval-store
and friends but not --system, --remote or --remote-store, which nix build also takes a value for.
Under ADR-3f81 the loop pairs them; a flag with nothing after it is refused the way TASK-a86f
refused the ones the table did list.
