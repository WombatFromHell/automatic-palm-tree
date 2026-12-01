---
id: LOG-852de9a7d02b
type: log
title: reproduced on demand with /var/mnt/data0/temp/flakeroot/repro-a86f.sh (PATH stubs recording argv
created: 2026-12-01T20:30:10Z
author: josh@methyl-bazzite
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
about: TASK-a86fd03bb5dd
seq: 2
schema: 4
version: 1
---

 token by token; every recipe exited 0): 'njust nhm build --option' -> nh[home][build][--option][][][/home/josh/.config/flakeroot] -- two empty arguments; 'njust clean -k' -> nh[clean][all][-k][--ask] -- the value is gone and -k is bare; 'njust os-build methyl --override-input' -> nix[build][...][--out-link][...][--override-input] -- bare flag, empties swallowed because just joins the variadic args and bash re-splits. Minimised: one value-consuming flag as the last token of *args. Hypothesis: the loop reads "${arr[i + 1]:-}" (and "${arr[i + 2]:-}"), so a trailing flag yields an empty string that becomes an argument, or nothing after a re-split; the loop never checks that a value exists. Refuted if any site guards the index or any shape exits non-zero -- none does: all three exit 0. Seven sites, all in the three parsing loops: _clean lines 294 and 296, _deploy lines 497, 499, 504, _nh lines 707 and 709.
