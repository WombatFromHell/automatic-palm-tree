---
id: LOG-df796aca2ae5
type: log
title: "e2e proof: nix eval via support.nix featurePackage \"mitos\" -> name mitos-0.4.0, mainProgram ms,"
created: 2026-12-29T17:16:42Z
author: josh@methyl-bazzite
scope:
  - features/hm-mitos/_package.nix
  - features/hm-mitos/home.nix
about: TASK-8845eb0abfe4
seq: 5
schema: 4
version: 1
---

 changelog .../releases/tag/v0.4.0, platforms [x86_64-linux]; nix build of the real package green — unpack of the real 30.7MB deb, patchelf rewrite of the real ELF, and installCheck (HOME shim + ms --health rust | grep parser + version stamp) all pass in the sandbox, i.e. upstream's own release gate passes against the bytes we install. Output smoke: ms/mitos/hx all print 'mitos 0.4.0 (29835757)'; MITOS_RUNTIME baked in every wrapper pointing at $out/lib/mitos/runtime; runtime tree complete (grammars/queries/themes/tutor/dictionaries); LICENSE at share/licenses/mitos/LICENSE.
