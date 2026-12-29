---
id: LOG-cfbd4721b16a
type: log
title: "evidence: 'hm-mitos' added beside 'hm-ank' in hosts/methyl-base/extras.nix (methyl NixOS tier,"
created: 2026-12-29T17:21:03Z
author: josh@methyl-bazzite
scope:
  - hosts/methyl-base/extras.nix
  - hosts/methyl-base/standalone.nix
about: TASK-44b5bf1f2948
seq: 1
schema: 4
version: 1
---

 reached via methyl-kde -> methyl-gaming -> extras) and hosts/methyl-base/standalone.nix (bazzite + standalone tier). Default per the frozen criterion: hosts that already carry an editor feature; propyl (methyl-common: core/base/graphical) and methyl-test (nixos-btrfs only) carry none and stay untouched. Proof: nix eval of flake.outputs.homeConfigurations.josh@methyl-bazzite -> home.packages contains mitos-0.4.0.
