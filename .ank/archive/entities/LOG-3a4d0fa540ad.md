---
id: LOG-3a4d0fa540ad
type: log
title: "reproduced against the argv stub harness (tests/njust.bats' stub nix, token-by-token): just gc ->"
created: 2026-12-01T20:13:09Z
author: josh@methyl-bazzite
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
about: TASK-ef3ca1327358
seq: 3
schema: 4
version: 1
---

 nix [store][gc][--option][show-trace][true][--option][connect-timeout][5][--option][extra-experimental-features][nix-command][flakes]; history-user and wipe-user identical. Minimised: 'info', which bash parses on the recipe line itself, yields [--option][extra-experimental-features][nix-command flakes] -- one token. So the boundary is lost only where _exec re-joins {{ cmd }} into arr=({{ cmd }}), which word-splits; the outer recipe's quotes are consumed by bash there. Confirmed against the real client (nix 2.35.4): nix --option extra-experimental-features nix-command flakes store gc --dry-run -> "error: 'flakes' is not a recognised command"; nix store gc --dry-run -> 1427 store paths would be deleted, exit 0; nix show-config -> experimental-features = fetch-tree flakes nix-command, so the opt-in is already on and the option is dead weight; the comma spelling nix-command,flakes warns "unknown experimental feature 'nix-command,flakes'", so there is no single-token spelling to keep.
