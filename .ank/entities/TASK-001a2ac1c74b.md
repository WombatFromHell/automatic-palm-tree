---
id: TASK-001a2ac1c74b
type: task
slug: njust-asserts-the-refusal-from-nh-s-one-value-fl
title: njust asserts the refusal from _nh's one-value flag list
created: 2026-12-01T21:08:21Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/njust.bats
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  njust nos -p and njust nhm build -c exit non-zero naming the flag and call no client, asserted token by token in tests/njust.bats: _nh guards its one-value flag list today but the suite never asserts it, so dropping that guard would pass. That suite floor raised in tests/suite-ledger.txt, and bash tests/run.sh green.
verify: [gate]
proof:
  - type: test
    ref: local/0da4bd8733ea@b95c467
    tree: scope/47c8acdca6c9
    criteria: 3a3dfd466dff
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---

TASK-a86f guarded seven branches and asserted three of them: _clean's -k and --max, _deploy's -o,
and _nh's two-value --override-input. _nh's long one-value list (-c -H -f -e -o -d -j -I -U -s -b
-p and the long spellings) is guarded but unasserted, so dropping that guard would pass the suite.
