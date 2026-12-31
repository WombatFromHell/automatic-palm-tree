---
id: ADR-66d0e8d8e03d
type: adr
slug: llama-handoff-frees-vram-for-inference-server-te
title: llama-handoff frees VRAM for inference-server tests via BindsTo cascade plus runtime enumeration
created: 2026-12-31T19:13:37Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/hm-llamaswap/home.nix
  - lib/inference-router.nix
  - tests/llamaswap.nix
constraint: |
  llama-handoff stops every active *-server@*.service instance and llama-swap.service, runs the command, and restarts llama-swap.service (trap, preserving the command's exit status) without ever hardcoding backend unit names: inclusion comes from mkServerUnit's BindsTo cascade plus runtime enumeration of active *-server@*.service units, and the tool is shipped only by hm-llamaswap when the router is active.
enforced_by:
  - lib/inference-router.nix#mkServerUnit
ratified: 5e0c8fcc2f68
anchor: c73a6c07c9e46db15fe568e651efe9903fd9260e
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-31T19:20:00Z
schema: 4
version: 2
---

Inference-server module testing needs a window with no engine holding VRAM: the router and every loaded model must be down while a test command runs, then the router must come back. That window is novel sub-functionality, not an existing unit's behaviour, so it is decided here rather than left to the first implementation.

Decision: ship `llama-handoff <cmd>` from features/hm-llamaswap/home.nix, alongside llama-swap-unload, gated on features.llamaswap.active. Flow: enumerate active `*-server@*.service` instances and stop each, then stop llama-swap.service, then sleep 5, then run `"$@"`, then restart llama-swap.service via an EXIT trap installed only after the stop succeeds, exiting with the command's status. Abort before running the command if a stop fails, so a test never runs against VRAM a failed stop left held. `systemctl stop` blocks until inactive (engines TimeoutStopSec=20), so the sleep is a drain cushion, not synchronization. Restarting the router does not resurrect engines: they are on-demand via the keeper, so the test window starts clean.

Automatic inclusion: no backend unit name is ever hardcoded. mkServerUnit (lib/inference-router.nix) binds every routed engine unit to llama-swap.service with BindsTo when router.active, so stopping the router cascades to all of them, and a new backend using mkServerUnit is included with no change to the handoff. Runtime enumeration is the backstop for engines started manually or a backend that bypasses mkServerUnit.

Rejected: a hardcoded list of backend units in hm-llamaswap (breaks on the next backend), and an eval-time registry where each backend registers its template into a features.llamaswap option for hm-llamaswap to aggregate (duplicates knowledge BindsTo already encodes, and a forgotten registration fails silently). The enumeration relies on the `*-server@` naming convention; a renamed template still rides the BindsTo cascade, only enumeration would miss it.

Consequences: lib/inference-router.nix needs no change for this; the invariant to preserve is mkServerUnit's BindsTo. tests/llamaswap.nix asserts the active host ships llama-handoff with the enumeration, stop, and trap-restart, and that a host without hm-llamaswap ships none.
