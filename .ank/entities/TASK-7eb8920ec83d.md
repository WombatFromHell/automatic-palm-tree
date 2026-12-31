---
id: TASK-7eb8920ec83d
type: task
slug: split-lightweight-default-gate-from-heavy-nix-mo
title: Split lightweight default gate from heavy Nix modules
created: 2026-12-31T20:19:49Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/run.sh
  - tests/ci.bats
  - TEST_DESIGN.md
blocked_by: []
done_criteria: |
  Default tests/run.sh skips heavy host/output evals, tests/suite.nix, and graphics-smoke while retaining lightweight stub/lint and small fixture builds; --heavy runs heavy jobs serially through tests/nix-eval.sh; unselected tiers print skip; ledger registration and CI tests remain correct; targeted bats and floors pass.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/77f92b33bc9a@3b27b15
    tree: scope/d36acac01b44
    criteria: 713fbda298f6
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---

Implement the lightweight/heavy split described in the accompanying ADR. Preserve the existing gate_job/nix-eval.sh memory and timeout behavior. Add explicit light/heavy job lists, serial heavy execution, skip verdicts for unselected tiers, and registration exceptions for moved ledgered eval suites. Update CI expectations and TEST_DESIGN.md, then run targeted bats and floors without launching the heavy modules.
