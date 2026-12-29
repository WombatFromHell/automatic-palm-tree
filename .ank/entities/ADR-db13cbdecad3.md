---
id: ADR-db13cbdecad3
type: adr
slug: a-suite-contributes-assertions-and-the-gate-repo
title: A suite contributes assertions, and the gate reports the count it measured
created: 2026-12-28T01:35:28Z
author: josh@methyl-bazzite
status: accepted
scope:
  - tests/helpers.bash
  - tests/disk-fixture.bash
  - tests/support.nix
  - tests/suite-ledger.txt
  - tests/*.nix
  - tests/*.bats
  - tests/run.sh
constraint: |
  A shared test fixture is a plain function in the file that owns the suite using it, never a registry, a config file or a framework, and it ships only once it removes two or more call sites. A fixture imports no repo module, names no script under test, never branches on being a fixture, and asserts no implementation string, so a derivation is read only to prove what its build produced; adding a scenario costs one factory call plus one assertion. Fixture content too slow per test is built once for the file and copied per test, never rebuilt inside a test body. Every gate verdict reports the assertion count it measured, and a count below the floor in the ledger fails the gate rather than printing ok: a suite that contributes no checks fails the tier.
enforced_by:
  - tests/floors.sh#count
  - tests/disk-fixture.bash#fixture_setup_file
  - tests/support.nix#fixtureHost
  - tests/helpers.bash#stub
supersedes: ADR-31bf2f9a6a3d
ratified: 4a6c5d950227
anchor: 2fe9ef0ab9e7546c3a12fcc1e91ba1c610917b83
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-29T18:35:19Z
schema: 4
version: 2
---

Supersedes ADR-31bf2f9a6a3d with one change: the shared-fixture threshold moves from three or more call sites to two or more. The valinor/pyroclast backend harness is the first consumer of the new threshold: two suites share the unit, wrapper, and fragment shape, and the duplication removed is roughly ten assertions per suite, not one call site's worth. Everything else — plain function, no registry, no implementation-string assertions, floor ratchet, verdict counts — is unchanged.
