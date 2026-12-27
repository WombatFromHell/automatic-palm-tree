---
id: LOG-d4adb430f9ee
type: log
title: "TDD clauses before edit: (1) document --ctx-size/--ctx arrays and YAML command strings produce"
created: 2026-12-27T01:37:15Z
author: josh@methyl-bazzite
scope:
  - features/hm-valinor/_router.nix
  - features/hm-pyroclast/_router.nix
  - tests/inference-router.nix
  - tests/run.sh
  - features/hm-valinor/SETUP.md
  - features/hm-pyroclast/SETUP.md
about: TASK-d7225ff6470e
seq: 2
schema: 4
version: 1
---

 capabilities.context; (2) extraServeArgs are appended and win; (3) last occurrence wins, while missing, zero, negative, non-integer, or equals-form values omit capabilities; (4) both shipped writers emit the JSON and tests/run.sh includes the regression. Reading: invalid last occurrence overrides an earlier valid one; existing full-fragment rewrites remain.
