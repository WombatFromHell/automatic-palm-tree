---
id: LOG-81a0dafda154
type: log
title: "TDD clauses: (1) ledger kinds attrs/checks are eval suites; (2) default registration is an exact"
created: 2026-12-28T00:18:41Z
author: josh@methyl-bazzite
scope:
  - tests/run.sh
  - tests/suite.nix
  - tests/floors.sh
  - tests/ci.bats
  - tests/suite-ledger.txt
  - TEST_DESIGN.md
about: TASK-6841526a258e
seq: 2
schema: 4
version: 1
---

 import in tests/suite.nix or a wave_jobs label naming tests/<file>; (3) tests/suite.nix and drive-only tests/vm-fixture.nix are explicit exceptions; (4) removing an eval import while retaining its file and ledger row must produce a FAIL naming that suite; (5) existing bats registration, floors, memory scopes, and drive skips remain unchanged. The regression will use tests/llamaswap.nix and the existing PATH-stub gate harness.
