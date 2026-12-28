---
id: LOG-167c1f0bba1d
type: log
title: "Backend harness: valinor and pyroclast now call support.nix"
created: 2026-12-28T01:37:54Z
author: josh@methyl-bazzite
scope:
  - tests/support.nix
  - tests/valinor.nix
  - tests/pyroclast.nix
  - tests/suite-ledger.txt
about: TASK-113e85267621
seq: 1
schema: 4
version: 1
---

 backendUnitTest/backendEnvTest/backendWrapperTest/backendFragmentTest/backendWithoutRouterTest; unit/wrapper/fragment/without-router literals live once. Red was watched (harness call before implementation: 0/6). Counts unchanged (6, 7), so no ledger edit needed. ADR-db13cbdecad3 (2+ consumer threshold) is proposed and still needs ratification before the harness counts as shipped under the new rule.
