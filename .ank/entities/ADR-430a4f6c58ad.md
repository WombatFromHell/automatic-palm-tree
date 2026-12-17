---
id: ADR-430a4f6c58ad
type: adr
slug: llama-swap-is-the-host-s-single-inference-listen
title: llama-swap is the host's single inference listener; backends contribute models and never bind ports
created: 2026-12-06T17:45:24Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/hm-llamaswap/**
  - features/hm-llama/home.nix
  - features/hm-strata/_router.nix
constraint: |
  llama-swap is the only process listening for the host's inference API: backend features write model fragments into the shared config dir and never bind a port themselves, and every top-level scalar (healthCheckTimeout, globalTTL) is set in the router's store config and nowhere else.
ratified: 9fcbe0ae5344
anchor: b987baea98b92a59fd05ce794a7c26209d41f996
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-06T17:53:04Z
schema: 4
version: 3
---

The card is the constraint: one 16 GB GPU cannot hold several GGUFs and EXL3 models resident, so the router loads a model on request and unloads it when idle (systemctl --user stop, TTL 300 by default). That only works if exactly one process owns the listener.

Contract, as the code holds it:

- features/hm-llamaswap/home.nix owns the unit, the port, and every top-level scalar. ExecStart is a shim, not the binary: it validates the merge natively (-validate) and only then execs llama-swap with its arguments unchanged, because llama-swap crash-loops on a bad merge and Restart=always hides it. Whether a listed model can be served is not the shim's call: the check it used to make -- every fragment's cmd executable, matched as a YAML pattern against JSON fragments -- never fired on a rendered fragment, and the keeper now refuses a model whose unit is gone, by name, while the rest of the router keeps serving.
- Backends (features/hm-llama/home.nix, features/hm-strata/_router.nix) write model fragments into ~/.config/llama-swap, where a user's own *.yml merges alongside them -- models are userspace files, not eval data, so adding a model is a file and no rebuild.
- A fragment cannot set a top-level scalar: two sources with different values is a llama-swap merge error, verified against the pinned binary with -validate; a duplicate model id is a hard error naming the file.
- Listing the feature sets features.llamaswap.active, which every backend asserts against, so a host that lists a backend without the router is a config error, not a silent no-router boot.
