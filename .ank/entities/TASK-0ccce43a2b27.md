---
id: TASK-0ccce43a2b27
type: task
slug: fix-radiance-installcheckphase-syntax-error-uncl
title: Fix radiance installCheckPhase syntax error (unclosed for loop)
created: 2026-12-31T19:27:27Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-radiance/_package.nix
  - tests/radiance.nix
blocked_by: []
done_criteria: |
  The radiance derivation's installCheckPhase parses as valid shell (bash -n clean) and the derivation builds through installCheckPhase; a regression test proves the kernels.rkb loop is well-formed
criteria_by: creator
verify: [gate]
method: diagnose
proof:
  - type: test
    ref: local/bd688b23481a@8686e16
    tree: scope/5545677bafd1
    criteria: a39601fed984
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---

Build error reported by the operator: radiance installCheckPhase fails in the generated stdenv setup script with "syntax error: unexpected end of file from \`for' command" (setup line 1795, EOF at 1809), failing home-manager-generation. Suspected cause: duplicated `for f in kernels.rkb kernels_moe.rkb; do` line in features/hm-radiance/_package.nix installCheckPhase, leaving the outer loop unclosed. Fix the cause only, add a regression test, and rebuild the radiance derivation through installCheckPhase.
