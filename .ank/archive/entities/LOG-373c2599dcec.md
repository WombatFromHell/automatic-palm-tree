---
id: LOG-373c2599dcec
type: log
title: "fix at the seven measured sites: each value-consuming branch now checks the index before reading it"
created: 2026-12-01T20:33:52Z
author: josh@methyl-bazzite
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
about: TASK-a86fd03bb5dd
seq: 3
schema: 4
version: 1
---

 -- (( i + 1 < ${#arr[@]} )) (or i + 2 for --option/--override-input) or { echo "Error: '$a' needs a value" >&2; exit 1; } -- and the value is read as "${arr[i + 1]}" with no :- default. Regression tests in tests/njust.bats were written before the fix and seen red: both failed assert_status 1 with status 0, printing 'nh home build --option   /home/josh/.config/flakeroot' and 'nh clean all --max -k 3 -K 6h --ask'. After the fix the same invocations exit 1 naming the flag and record no client call at all. Rerunning repro-a86f.sh: nhm build --option, clean -k, os-build methyl --override-input, nos --override-input home, os-build methyl -o each exit 1 with the flag named; clean --keep 3 still forwards nh[clean][all][--keep][3][--ask]. tests/njust.bats 98/98, floor raised 183 -> 201, bash tests/run.sh green (371 passed, 657 assertions).
