---
id: LOG-e94e4b6ad215
type: log
title: "released: criterion factually wrong: buildInputs stdenv.cc.cc.lib unnecessary — readelf shows the"
created: 2026-12-29T17:15:35Z
author: josh@methyl-bazzite
scope:
  - features/hm-mitos/_package.nix
  - features/hm-mitos/home.nix
about: TASK-8845eb0abfe4
seq: 2
schema: 4
version: 1
---

 binary's NEEDED set (libgcc_s.so.1, libm.so.6, libc.so.6) is already covered by the prebuilt-elf rpath; amend before writing code
