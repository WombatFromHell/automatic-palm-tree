---
id: TASK-9a97cb9da5cb
type: task
slug: share-inference-fragment-writers-without-changin
title: Share inference fragment writers without changing radiance behavior
created: 2026-12-31T19:47:43Z
author: josh@methyl-bazzite
status: done
scope:
  - lib/inference-router.nix
  - lib/inference-router.py
  - features/hm-radiance/_router.nix
  - tests/inference-router-test.py
  - tests/inference-router.nix
  - tests/radiance.nix
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  The shared Python module owns both repo and radiance routing fragment generation; mkFragmentWriter supports the radiance adapter while valinor/pyroclast behavior is unchanged; radiance .yml/.yaml discovery, served-name IDs, stem-based units, proxy/context fields, invalid-document entries, runConfigs fallback, JSON/absolute-command output, and capabilities-only rewrite suppression are preserved by characterization tests; the targeted suites and full gate pass.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/99c0fb3d01c5@7cdef6d
    tree: scope/2d6dd6736d92
    criteria: bad5a775b5bf
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 7
---

Implement the compatibility-first shared adapter described in the accompanying ADR. First add literal characterization tests for the current radiance behavior and watch the new shared-API tests fail before implementation. Then move the radiance policy into lib/inference-router.py, extend mkFragmentWriter with the minimal format/command/extra-doc inputs, migrate features/hm-radiance/_router.nix, and update behavior tests and ledger entries. Do not change radiance semantics to match the repo adapter.
