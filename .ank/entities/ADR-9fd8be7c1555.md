---
id: ADR-9fd8be7c1555
type: adr
slug: hm-nixgl-is-deprecated-gui-gpu-discovery-comes-f
title: "hm-nixgl is deprecated: GUI GPU discovery comes from lib/graphics.nix or the host's own mesa, and nixGL is deleted when its consumers hit zero"
created: 2026-12-21T02:11:13Z
author: josh@methyl-bazzite
status: accepted
scope:
  - lib/graphics.nix
  - hosts/methyl-base/standalone.nix
  - features/hm-dsh/home.nix
  - features/hm-ghostty/home.nix
  - features/hm-zed/home.nix
constraint: |
  No host adopts hm-nixgl newly; a GUI feature package gets GPU driver discovery from lib/graphics.nix (five --set pins over a stack that resolves nixpkgs mesa through its RUNPATH) or unwrapped from the host's own mesa, and hm-nixgl plus its wrap-test branch are deleted once its last consumer migrates.
supersedes: ADR-ce747878a9fb
ratified: f05dc7533899
anchor: f5e56bde83da31ff46d348bc9d32cfde1e337653
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-21T02:12:29Z
schema: 4
version: 2
---

nixGL is the repo's retired GPU route for non-NixOS hosts. Evidence per consumer, read from the tree:

- hm-brave is proven off nixGL on host mesa (PLAN-hm-brave-host-gl slices 8-12); its wrap is now lib/graphics.nix, the one definition of the five discovery pins (--set, absolute store paths, never LD_LIBRARY_PATH).
- hm-dsh is the last live consumer (methyl-bazzite standalone). Its end state is identity, not the helper: a raw Electron AppDir bundling its own GL/EGL stack that already runs unwrapped on NixOS, and nixGL's combined wrapper injects driver dirs through LD_LIBRARY_PATH -- the one var the graphics taxonomy forbids.
- hm-ghostty's end state is identity: raw pkgforge AppImage, statically linked launcher exports its own GL/driver search paths from the AppDir; the helper's contract (nixpkgs-mesa RUNPATH resolution) does not cover a raw unpatched AppDir.
- hm-zed is the one unconsumed module that can take the helper as-is (prebuilt binary patched at package level via lib/prebuilt-elf.nix), gated on the HANDOFF-graphics-env-leak item-1 zed env-capture design; until then it runs unwrapped if enabled without hm-nixgl.

Deletion was PLAN-closure-size S2, in order: dsh to identity, drop "hm-nixgl" from hosts/methyl-base/standalone.nix, delete features/hm-nixgl, flip tests/home.nix and retire wrap.nix's nixGL branch (the fixtures in wrap.nix/home.nix/loader.nix list hm-nixgl in their own feature sets, so the nixGL branch keeps coverage until the module itself goes). The 2.2 GB nixGLCombinedWrapper leaves the generation with it.

Deletion landed (d7e178f): hm-nixgl is gone, dsh/ghostty/zed run identity, hm-brave runs on host mesa, and the tests assert the graphics contract. ADR-ce747878a9fb is retired by this supersession: its mkIf-on-!isNixOS and HM-enum mechanics governed until deletion, and its "feature code wraps GPU applications with lib.nixGL.wrapGpu" clause retires with them. This entity re-creates ADR-9d68080282c2 under a fresh id so the supersession edge is ratified at accept: the original was accepted before any supersedes edge existed, and supersedes cannot be repointed after ratification.
