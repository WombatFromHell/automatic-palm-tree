---
id: TASK-5302def575ef
type: task
slug: pinned-deb-give-runtime-so-files-the-binary-s-rp
title: "pinned-deb: give runtime .so files the binary's rpath so libstdc++ grammars dlopen"
created: 2026-12-29T18:55:23Z
author: josh@methyl-bazzite
status: done
scope:
  - modules/packages/pinned-deb.nix
  - tests/pinned-deb.nix
  - features/hm-mitos/_package.nix
blocked_by: []
done_criteria: |
  modules/packages/pinned-deb.nix gives every .so in the runtime tree the same rpath as the binary (patchelf --set-rpath), because tree-sitter grammars that NEED libstdc++.so.6 cannot dlopen when only the binary carries a store RUNPATH — the system libstdc++ then resolves and the parser is unavailable. tests/pinned-deb.nix's stub ships a real C++ shared library (NEEDED libstdc++) in place of the text stub, and the layout asserts the installed grammar carries the rpath. features/hm-mitos/_package.nix's extraCheck asserts the yaml parser loads strictly (not a grep that also matches 'unavailable'). Proof: the stub fixture build is green, a real build of the mitos package is green with the yaml health proof passing, and the gate is green.
criteria_by: creator
verify: [gate]
proof:
  - type: test
    ref: local/7f5457cf1126@ea301ad
    tree: scope/68cd6500c632
    criteria: 53bbda14c634
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---
