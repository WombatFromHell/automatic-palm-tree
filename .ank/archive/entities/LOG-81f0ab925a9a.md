---
id: LOG-81f0ab925a9a
type: log
title: "Runtime slice done: mkDocServer execs the shared lib/inference-router.py (PyYAML); Valinor keeps"
created: 2026-12-27T00:08:46Z
author: josh@methyl-bazzite
scope:
  - lib/inference-router.nix
  - features/hm-valinor/_server.nix
  - features/hm-pyroclast/_server.nix
  - tests/valinor.nix
  - tests/pyroclast.nix
  - lib/inference-router.py
  - tests/inference-router-test.py
  - tests/inference-runtime.nix
  - tests/run.sh
about: TASK-542275272e40
seq: 4
schema: 4
version: 1
---

 its pre-exec hook, Pyroclast its serve prefix + BIN/HIP guards; repeated flags passed as --extra-arg=/--command-arg= so leading-dash values survive argparse; no jq parser remains. Wrapper contract tests, runtime smoke (inference-runtime) and parser contract (inference-router) all green; full gate 305/305. Also fixed the unrelated valinor version-drift that reddened the gate: testValinorEngineBuild now derives the version from the pin (removePrefix v tag) instead of a literal, and the stale v1.1.8 doc refs in _package.nix/SETUP.md updated to v1.1.10 (those two files sit outside this task's recorded scope).
