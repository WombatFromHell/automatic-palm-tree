---
id: TASK-d32ed5ccc6b0
type: task
slug: add-bounded-timeout-to-the-shared-eval-runner
title: Add bounded timeout to the shared eval runner
created: 2026-12-31T20:03:26Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/nix-eval.sh
  - tests/nix-eval.bats
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  tests/nix-eval.sh supports TEST_TIMEOUT_SEC (default 300, 0 disables), stops a scoped unit and returns 124 on timeout, applies timeout to the existing unscoped fallback, preserves MemoryMax/MemoryHigh/MemorySwapMax and periodic peak reporting, and has red-green bats coverage with updated floors.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/2168226e3026@7cdef6d
    tree: scope/4b3360cbbe23
    criteria: 67cb32509a6e
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 5
---

Reuse tests/nix-eval.sh rather than adding another runner. Add a wall-clock timeout while preserving ADR-3ffe3179ebdf's accepted no-bus plain-exec fallback. The scoped path must stop the transient unit and return 124; the fallback must use GNU timeout when enabled. Keep the existing MemoryMax/MemoryHigh/MemorySwapMax settings and 0.1s MemoryCurrent/MemoryPeak/MemorySwapPeak polling unchanged. Add literal bats tests for scoped and fallback timeout behavior, then update the assertion floor.
