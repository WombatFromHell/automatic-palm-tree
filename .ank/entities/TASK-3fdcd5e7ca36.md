---
id: TASK-3fdcd5e7ca36
type: task
slug: replace-strata-fixtures-with-the-shared-inferenc
title: Replace strata fixtures with the shared inference backend shape
created: 2026-12-27T23:07:06Z
author: josh@methyl-bazzite
status: open
scope:
  - tests/home.nix
  - tests/llamaswap.nix
  - tests/suite.nix
  - tests/suite-ledger.txt
  - tests/strata.nix
  - tests/strata-server.bats
blocked_by: []
done_criteria: |
  After ADR-c0bc9b60808c is ratified, replace hm-strata fixtures with hm-valinor or hm-pyroclast, remove strata-specific suite imports, ledger entries, and test files, and preserve the shared router and unit behavior; targeted eval and gate checks pass.
criteria_by: creator
verify: [gate]
method: tdd
schema: 4
version: 3
---

Implementation waits for human ratification of ADR-c0bc9b60808c. Leave unrelated dead-scope faults untouched.
