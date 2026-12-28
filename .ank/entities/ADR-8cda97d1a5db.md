---
id: ADR-8cda97d1a5db
type: adr
slug: ledgered-eval-suites-must-be-registered-to-run
title: Ledgered eval suites must be registered to run
created: 2026-12-28T00:14:06Z
author: josh@methyl-bazzite
status: accepted
scope:
  - tests/run.sh
  - tests/suite.nix
  - tests/floors.sh
  - tests/ci.bats
  - tests/suite-ledger.txt
  - TEST_DESIGN.md
constraint: |
  Every ledgered eval suite intended for the default gate must be imported by tests/suite.nix or listed in tests/run.sh wave_jobs, with explicit exceptions for the entry point and out-of-gate suites; an unregistered suite fails the gate.
ratified: 35ae4de82326
anchor: e72f1b3c554cbb0437770541c2348fbce97fbc8a
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-28T00:15:00Z
schema: 4
version: 2
---

The current ledger floors assertion counts but does not prove that a suite is registered. The default gate has separate manual registrations in tests/suite.nix and tests/run.sh, so a suite can remain present and ledgered while silently losing execution.

Keep the existing flat suite layout and assertion ledger. Add a static registration invariant and a regression test; do not introduce a fixture registry, config framework, or automatic import of every tests/*.nix file. Explicitly exempt the nix-unit entry point and documented out-of-gate eval suites. Update TEST_DESIGN.md to state the invariant rather than maintaining a stale inventory.
