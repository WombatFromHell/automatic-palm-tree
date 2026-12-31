---
id: LOG-a7d20ada7b55
type: log
title: "Implemented lightweight/heavy split in tests/run.sh: default light_jobs retains small fixture"
created: 2026-12-31T20:26:14Z
author: josh@methyl-bazzite
scope:
  - tests/run.sh
  - tests/ci.bats
  - TEST_DESIGN.md
about: TASK-7eb8920ec83d
seq: 2
schema: 4
version: 1
---

 builds; heavy_jobs contains host/output evals and graphics-smoke; --heavy selects heavy jobs serially through launch/wait and tests/nix-eval.sh; unselected tiers print skip. Added out_of_gate_eval_suites registrations and updated tests/ci.bats plus TEST_DESIGN.md. Red before implementation; green ci.bats + nix-eval.bats 17/17, bash -n, shellcheck, shfmt, floors, diff-check. Stubbed heavy run selected heavy jobs only with no duplicate verdicts. Full gate deferred while pyroclast uses ~20GB RSS. ADR for the policy split is proposed and needs human ratification.
