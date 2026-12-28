---
id: ADR-c7ee8d19f986
type: adr
slug: hm-llama-builds-the-frozen-llama-cpp-pin-on-vulk
title: hm-llama builds the frozen llama.cpp pin on Vulkan, not nixpkgs' own fetch
created: 2026-12-06T17:45:36Z
author: josh@methyl-bazzite
status: superseded
scope:
  - features/hm-llama/**
constraint: |
  The llama.cpp tree hm-llama builds is the frozen `llama` tack pin (rev 74e7f446, which carries the qwen4 arch), used as the src of nixpkgs' unstable llama-cpp recipe with vulkanSupport, so `tack update llama` is the only way the server's bytes move.
ratified: 06203abc5ff6
anchor: 059d3f040901bd0c094370618700908e1784810d
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-06T17:53:04Z
schema: 4
version: 4
---

Two decisions, both binding on what the server's bytes are:

1. The tree is the pin. nixpkgs' unstable llama-cpp recipe (vulkanSupport on; the flags follow upstream's own .devops/vulkan.Dockerfile: no -march=native, backends as dlopen()ed libraries, every CPU ISA variant compiled so dispatch picks one at runtime) takes src = tackPins.llama instead of nixpkgs' GitHub fetch, frozen at 74e7f446 so the qwen4 arch is in the tree. A build check fails the derivation unless `llama-server --version` names the pin's commit. The chat UI is built in the same tree, the way the Dockerfile's web stage does it, so no Hugging Face download happens at build time.

2. Vulkan, not ROCm. The HIP derivation (./_rocm_package.nix, the `llama-rdna` pin) is disabled for now; hm-strata's engine carries the ROCm side, so the two servers use different backends and neither needs nixGL-wrapping -- libvulkan comes from nixpkgs as a runtime dependency and the ICD is the host's own.

The server runs as llama-server@<name>.service, not as llama-swap's direct child: a unit gives each model its own journal, a cgroup systemd can kill, and a restart that recovers a hang without the router knowing. llama-swap fork/execs cmd and watches that child, so cmd is a keep program (start the unit, hold the child open for its lifetime) and cmdStop stops the unit; the unit is BindsTo llama-swap.service. Models are a userspace file (~/.config/llama/models.json), and entries carry llama.cpp's serve arguments, not a command line: the writer prepends the server's store path and the `serve` subcommand (`llama` is a dispatcher, and a bare `llama-server` in a userspace file would depend on a PATH the unit does not carry). --port is the feature's unless the entry names one, and the proxy applies the same rule.
