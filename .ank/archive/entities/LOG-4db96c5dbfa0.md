---
id: LOG-4db96c5dbfa0
type: log
title: "Implemented: llama-swap-unload replaced by llama-handoff in features/hm-llamaswap/home.nix"
created: 2026-12-31T19:16:52Z
author: josh@methyl-bazzite
scope:
  - features/hm-llamaswap/home.nix
  - tests/llamaswap.nix
  - tests/suite-ledger.txt
about: TASK-1e9a6a541170
seq: 1
schema: 4
version: 1
---

 (writeShellApplication, runtimeInputs [pkgs.systemd], cfg.active-gated); tests/llamaswap.nix red (4/5, no llama-handoff package) then green 5/5; full nix-unit suite 221/221. ADR-66d0e8d8e03d still proposed; gate/done left for after ratification.
