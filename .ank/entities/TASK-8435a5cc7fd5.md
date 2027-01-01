---
id: TASK-8435a5cc7fd5
type: task
slug: robust-llama-swap-unload-plus-unmask-before-rest
title: Robust llama-swap-unload plus unmask-before-restart in llama-handoff
created: 2026-12-31T20:46:04Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-llamaswap/home.nix
  - tests/llamaswap.nix
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  llama-swap-unload ships only when features.llamaswap.active and shares llama-handoff stop flow -- enumerate active *-server@*.service instances, stop each, stop llama-swap.service, restore by trap that unmasks the enumerated units then restarts llama-swap.service -- wrapping no command; llama-handoff restore step explicitly unmasks the enumerated inference-server units before restarting llama-swap.service; tests/llamaswap.nix pins both shapes and the nix-unit suite is green.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/91fd084200a9@7cdef6d
    tree: scope/6bdbf3092bd5
    criteria: 0b038c89ad25
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 3
---

Reverses part of TASK-1e9a6a541170 (deprecation of llama-swap-unload) at the user request: a robust unload ships again, sharing handoff stop flow without wrapping a command, and handoff restore step unmasks enumerated units before restarting the router. ADR-66d0e8d8e03d stays satisfied: its constraint clauses all hold and its body already shipped handoff alongside llama-swap-unload.
