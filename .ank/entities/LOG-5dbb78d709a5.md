---
id: LOG-5dbb78d709a5
type: log
title: Implemented shared radiance adapter in lib/inference-router.py and optional
created: 2026-12-31T20:14:32Z
author: josh@methyl-bazzite
scope:
  - lib/inference-router.nix
  - lib/inference-router.py
  - features/hm-radiance/_router.nix
  - tests/inference-router-test.py
  - tests/inference-router.nix
  - tests/radiance.nix
  - tests/suite-ledger.txt
about: TASK-9a97cb9da5cb
seq: 5
schema: 4
version: 1
---

 format/extraDocs/keep/systemctl inputs in mkFragmentWriter. Migrated features/hm-radiance/_router.nix away from its heredoc. Characterization tests initially red (unexpected format kwarg), then green; added actual generated-writer fixture for .yml/.yaml, runConfigs, invalid docs, absolute commands, and capabilities-only suppression. Verification: inference-router build 0; radiance nix-unit 10/10; valinor 6/6; pyroclast 7/7; llamaswap 5/5; py_compile, floors, diff-check pass. Full gate deferred while pyroclast uses ~20GB RSS.
