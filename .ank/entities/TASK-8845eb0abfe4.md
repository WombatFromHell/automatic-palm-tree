---
id: TASK-8845eb0abfe4
type: task
slug: hm-mitos-feature-ms-mitos-hx-from-the-pinned-deb
title: "hm-mitos feature: ms/mitos/hx from the pinned .deb behind MITOS_RUNTIME"
created: 2026-12-29T17:07:40Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-mitos/_package.nix
  - features/hm-mitos/home.nix
blocked_by: [TASK-10d4440ae966]
done_criteria: |
  features/hm-mitos/_package.nix calls the pinned-deb helper with pin = tackPins._meta.mitos (version and hash from the lock record only), binary usr/lib/mitos/ms, runtime usr/lib/mitos/runtime, names ms (mainProgram) + mitos + hx each wrapped with MITOS_RUNTIME=$out/lib/mitos/runtime, and extraCheck = HOME=$TMPDIR shim plus --health rust grep parser. No buildInputs: the binary's NEEDED set (libgcc_s.so.1, libm.so.6, libc.so.6) is already covered by the prebuilt-elf rpath (makeLibraryPath takes the compiler's lib output). features/hm-mitos/home.nix adds the package to home.packages behind the feature gate (hm-ank shape); nix eval of the package succeeds and the gate is green.
criteria_by: creator
verify: [gate]
proof:
  - type: test
    ref: local/8ec1a8313b91@ccd84e0
    tree: scope/58e861490504
    criteria: c38b55612907
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 7
---
