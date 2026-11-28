---
id: ADR-cdb33575f50d
type: adr
slug: bootstrap-sh-picks-the-rebuild-tool-by-what-the
title: bootstrap.sh picks the rebuild tool by what the box has
created: 2026-11-28T17:50:36Z
author: josh@methyl-bazzite
status: accepted
scope:
  - bootstrap.sh
  - tests/bootstrap.bats
constraint: |
  bootstrap.sh runs sudo nixos-rebuild boot --install-bootloader whenever nixos-rebuild is present, dropping the user component from the flake key, and uses home-manager switch only where nixos-rebuild is absent; registry urls and keys still travel as --option, never env.
amends: [ADR-c676ea61920f]
ratified: 6957814a7168
anchor: e3ff098aadc0f2a8f3a7ea8193c5d0c8920c8339
verified:
  - by: josh@methyl-bazzite
    at: 2026-11-28T17:51:53Z
schema: 4
version: 2
---

ADR-c676ea61920f's constraint still binds and is unchanged here: the bootloader flag travels as --install-bootloader and the caches as --option, because nixos-rebuild-ng activates under env -i and sudo's env_reset drops NIX_CONFIG. What changed is how the tool is chosen. The old body routed a <user>@<host> target to home-manager switch, which activates only its own generation: a host-scoped feature could never take effect on a box that has nixos-rebuild, since the module reaches only the NixOS activation (ADR-5c6457edc158 makes every host record that activation, and nixosBase is on all three hosts). The argument shape was never the question - the box is.

So presence decides: command -v nixos-rebuild picks the rebuild, and the fallback keeps the standalone home-manager path for the bare host, which still requires the daemon trust --standalone arranges. The two branches cannot be distinguished from the target alone, and tests/bootstrap.bats now asserts both: case 1 on a box without nixos-rebuild, case 2 on a box with it.

The flake key needs the host component alone. ${target#@} only strips a leading @, so a user@host target reached nixos-rebuild as <user>@<host> and failed to match any flake output. The fix drops the user part, and tests/bootstrap.bats asserts the key ends #methyl, not #josh@methyl.

The rebuild path is not cache-free: bootstrap.sh reads config.flakeCache.bootstrap from the registry (ADR-29b0831fc6be) and passes the enabled urls and keys as --option, so a rebuild on a fresh box pulls the kernel and firmware from the caches instead of building them locally.
