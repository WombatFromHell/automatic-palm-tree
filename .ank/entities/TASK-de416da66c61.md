---
id: TASK-de416da66c61
type: task
slug: small-duplicates-and-table-driven-collapses
title: Small duplicates and table-driven collapses
created: 2026-12-28T01:33:22Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/vm-fixture.nix
  - tests/warnings.nix
  - tests/caches.nix
  - tests/loader.nix
  - tests/filesystems.nix
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  tests/vm-fixture.nix, tests/warnings.nix, tests/caches.nix, tests/loader.nix, and tests/filesystems.nix pass under bash tests/run.sh; the duplicated vm-fixture subvolume check and the warnings fixture-host tautology are gone; the tack registry literal is folded into the enabled-set test; loader helper and filesystems automount/config/deviceOf cases are table-driven with the same throw and dedupe guards; suite-ledger floors updated only with explanatory comments.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/f01810beffe3@7dab589
    tree: scope/fef648b543ed
    criteria: 454867c0cf87
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---

Rank 6/7: clear duplicates plus verbose-but-sound suites collapsed into one table each. Throw paths (unnormalized names, missing fs, duplicate entries) and dedupe guards stay; only restatements go.
