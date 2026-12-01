---
id: TASK-a86fd03bb5dd
type: task
slug: a-value-consuming-flag-with-no-value-is-refused
title: a value-consuming flag with no value is refused, not sent empty
created: 2026-12-01T19:22:20Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  Every recipe that parses flags (njust _deploy, _clean and _nh) refuses a value-consuming flag that has no value after it: njust nhm build --option, njust os-build methyl --override-input and njust clean -k each exit non-zero naming the flag, and no empty argument reaches the client. Measured today: njust nhm build --option sends nh home build --option '' '', and njust clean -k sends nh clean all -k with no value. Asserted in tests/njust.bats against the argv stubs token by token, that suite's floor is raised in tests/suite-ledger.txt, and bash tests/run.sh is green.
criteria_by: creator
verify: [gate]
method: diagnose
proof:
  - type: test
    ref: local/5bc86da26e81@c091013
    tree: scope/b8a1343e85ab
    criteria: 2e27c620c446
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---

The flag loops pair a value-consuming flag with `${arr[i + 1]:-}` and `${arr[i + 2]:-}`. When
the flag is the last token the substitution yields an empty string, which becomes an argument.

Measured against the stub clients (Nix 2.35.4, nh 4.x argv recorded token by token):

- `njust nhm build --option` -> `nh home build --option <> <>` (two empty arguments)
- `njust clean -k` -> `nh clean all -k --ask` (the value is gone, `-k` is bare)
- `njust os-build methyl --override-input` -> the empties vanish on the way into `build`,
  because just joins the variadic args and bash re-splits them, so `--override-input` reaches
  `nix build` bare.

Three clients, three shapes of failure, none of them reported. A missing value is a usage
mistake, so it should stop at the helper that parsed it rather than reach a client as an empty
argument.
