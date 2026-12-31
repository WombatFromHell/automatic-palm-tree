---
id: LOG-63fd66f82bf3
type: log
title: "Fixed: removed duplicated 'for f in kernels.rkb kernels_moe.rkb; do' in installCheckPhase; bash -n"
created: 2026-12-31T19:29:36Z
author: josh@methyl-bazzite
scope:
  - features/hm-radiance/_package.nix
  - tests/radiance.nix
about: TASK-0ccce43a2b27
seq: 3
schema: 4
version: 1
---

 clean. Regression test testRadianceInstallCheckKernelsLoopIsWellFormed red with duplicate reintroduced (9/10), green after (10/10); floors pass (12 attrs). Real nix build of radiance-9de96b drv completed 19:24 UTC (output timestamp), i.e. installCheckPhase passed on the fixed script.
