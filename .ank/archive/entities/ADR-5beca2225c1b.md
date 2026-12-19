---
id: ADR-5beca2225c1b
type: adr
slug: the-verification-gate-covers-flake-eval-and-ship
title: the verification gate covers flake eval and shipped scripts; the drive tier is opt-in
created: 2026-11-28T18:56:20Z
author: josh@methyl-bazzite
status: superseded
scope:
  - tests/run.sh
  - .ank/config.yml
  - TEST_DESIGN.md
constraint: |
  tests/run.sh, run without arguments, proves only the flake'\''s evaluated values and the shipped scripts; the drive tier (tests/terraform.bats on real filesystems plus tests/vm-fixture.nix) runs only through tests/run.sh --drive as the drivegate verifier, selected when the drive'\''s own files change, and prints a skip line rather than ok when it is not selected
ratified: f8db7ae07529
anchor: 0b527ec4109bbbbf4e5f461bd3d860fd8ccd2b04
verified:
  - by: josh@methyl-bazzite
    at: 2026-11-28T21:09:12Z
schema: 4
version: 3
---

tests/run.sh is the eval-and-stub gate: it proves the flake's evaluated values (nix-unit plus the eval suites and fixture builds) and the shipped scripts (shell lint plus the PATH-stub bats tiers). The drive tier -- tests/terraform.bats running real mkfs/blkid/mtools/sfdisk on sparse images, plus the tests/vm-fixture.nix host eval -- is not part of it: tests/run.sh --drive runs it, config.yml declares it as drivegate with inputs naming only the drive's own files, and a run without --drive prints a skip line for each tier rather than an ok. Every tier still goes through tests/nix-eval.sh inside its own memory scope and still reports its assertion floor, so narrowing what the gate selects narrows coverage only where nothing connected to the drive changed.
