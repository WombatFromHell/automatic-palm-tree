---
id: LOG-bd6fdb9f46ec
type: log
title: "Landed and committed: 402e723 removed tests/strata.nix, tests/strata-server.bats and their"
created: 2026-12-28T01:00:54Z
author: josh@methyl-bazzite
scope:
  - tests/home.nix
  - tests/llamaswap.nix
  - tests/suite.nix
  - tests/suite-ledger.txt
  - tests/strata.nix
  - tests/strata-server.bats
about: TASK-3fdcd5e7ca36
seq: 2
schema: 4
version: 1
---

 suite.nix imports and ledger entries; hm-valinor and hm-pyroclast carry the shared inference-router fixtures (tests/valinor.nix, tests/pyroclast.nix, tests/inference-router.nix). ADR-c0bc9b60808c is accepted and the gate is green. Running done.
