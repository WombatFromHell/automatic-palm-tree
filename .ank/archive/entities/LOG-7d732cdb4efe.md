---
id: LOG-7d732cdb4efe
type: log
title: "red watched: nix build -f tests/pinned-deb.nix exits 1 with 'getting status of"
created: 2026-12-29T17:12:01Z
author: josh@methyl-bazzite
scope:
  - modules/packages/pinned-deb.nix
  - tests/pinned-deb.nix
  - tests/run.sh
about: TASK-7f2a7b5a9539
seq: 3
schema: 4
version: 1
---

 modules/packages/pinned-deb.nix: No such file or directory' — the fixture names the behaviour (helper absent) before any helper code exists. Stub .deb itself evals and builds fine (dpkg-deb fixture is sound); the failure is the missing module, as the criterion states.
