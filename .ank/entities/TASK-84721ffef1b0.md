---
id: TASK-84721ffef1b0
type: task
slug: tests-mitos-nix-eval-tier-registered-in-the-suit
title: tests/mitos.nix eval tier registered in the suite with a ledger line
created: 2026-12-29T17:07:40Z
author: josh@methyl-bazzite
status: done
scope:
  - tests/mitos.nix
  - tests/suite.nix
  - tests/suite-ledger.txt
blocked_by: [TASK-8845eb0abfe4]
done_criteria: |
  tests/mitos.nix asserts the package name/version/src come from the lock record, the phases are installPhase+installCheckPhase, mainProgram is ms, platforms == ["x86_64-linux"], and doInstallCheck; it is registered in tests/suite.nix; tests/suite-ledger.txt carries its line; the gate is green.
criteria_by: creator
verify: [gate]
proof:
  - type: test
    ref: local/f5ccea7d2bba@ccd84e0
    tree: scope/b17d089c54bf
    criteria: 80912a6954fa
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---
