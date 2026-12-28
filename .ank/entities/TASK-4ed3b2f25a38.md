---
id: TASK-4ed3b2f25a38
type: task
slug: dsh-text-checks-to-shape-checks-build-tier-owns
title: dsh text checks to shape checks, build tier owns layout
created: 2026-12-28T01:33:18Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/dsh.nix
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  tests/dsh.nix passes under bash tests/run.sh; the installPhase hasInfix greps for desktop entry, CLI link, and launcher placement are gone, replaced by phases plus checksum-gate shape checks; the x64 asset, manifest/asset one-release, prerelease-tag naming, and provenance assertions remain; dsh-appdir.nix still proves layout; suite-ledger floors updated only with explanatory comments.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/ac857edd813e@7dab589
    tree: scope/eb0971eb9528
    criteria: d6a33764381b
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---

Rank 2: tests/dsh-appdir.nix re-runs the real installPhase and asserts layout, icon copy, and relative CLI. The eval text checks restate what the build proves. Keep the novel pin shape (x64, manifest gate, tag naming, provenance).
