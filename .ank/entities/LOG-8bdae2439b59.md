---
id: LOG-8bdae2439b59
type: log
title: Criterion clause 'nix flake check is green' cannot be satisfied here and was already red before
created: 2026-11-29T02:46:08Z
author: josh@methyl-bazzite
scope:
  - flake.nix
  - lib/default.nix
  - lib/builders.nix
about: TASK-d46efcc70be5
seq: 3
schema: 4
version: 1
---

 this change: a detached worktree of HEAD 41cca77 (pre-move) fails 'nix flake check --no-build' with error: path '...-dmemcg-booster-903e18c.drv' is not valid, peak=595MB. The gate is eval-only by policy (ADR-7d6e), so the equivalent proof is tests/run.sh green, 43s, plus all host configs evaluating.
