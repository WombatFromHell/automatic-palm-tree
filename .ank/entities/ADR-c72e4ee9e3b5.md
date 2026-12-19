---
id: ADR-c72e4ee9e3b5
type: adr
slug: the-verification-gate-proves-what-it-selects-and
title: The verification gate proves what it selects and prints a skip for what it does not
created: 2026-12-19T03:01:07Z
author: josh@methyl-bazzite
status: accepted
scope:
  - tests/run.sh
  - .ank/config.yml
  - TEST_DESIGN.md
constraint: |
  The verification gate proves the flake's evaluated values and the shipped scripts, and nothing beyond them. The drive tier runs only through its own flag, selected when the drive's own files change, and a tier that is not selected prints a skip line rather than ok, so a green gate never implies coverage it did not run. Every selected tier still runs inside its own memory scope and still reports the assertion floor it met.
enforced_by:
  - tests/run.sh#gate_job
supersedes: ADR-5beca2225c1b
ratified: 97fb266a030b
anchor: 916c67db45ee4b0f483f1438ea1f4856db5e7757
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-19T03:26:09Z
schema: 4
version: 2
---

Rewritten from ADR-5beca2225c1b under the shape-rewrite S0: the constraint states the gate's contract (what it proves, and that an unselected tier says skip) instead of naming the tiers' files; an enforced_by is added, which the old card lacked. Rule unchanged.


tests/run.sh is the eval-and-stub gate: it proves the flake's evaluated values (nix-unit plus the eval suites and fixture builds) and the shipped scripts (shell lint plus the PATH-stub bats tiers). The drive tier -- tests/terraform.bats running real mkfs/blkid/mtools/sfdisk on sparse images, plus the tests/vm-fixture.nix host eval -- is not part of it: tests/run.sh --drive runs it, config.yml declares it as drivegate with inputs naming only the drive's own files, and a run without --drive prints a skip line for each tier rather than an ok. Every tier still goes through tests/nix-eval.sh inside its own memory scope and still reports its assertion floor, so narrowing what the gate selects narrows coverage only where nothing connected to the drive changed.
