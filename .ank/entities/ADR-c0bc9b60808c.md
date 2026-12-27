---
id: ADR-c0bc9b60808c
type: adr
slug: inference-backends-use-the-shared-server-shape-n
title: Inference backends use the shared server shape, not hm-strata fixtures
created: 2026-12-27T23:06:51Z
author: josh@methyl-bazzite
status: accepted
scope:
  - lib/inference-router.nix
  - features/hm-llamaswap/home.nix
  - tests/home.nix
  - tests/llamaswap.nix
constraint: |
  LLM-server backends are discovered from the host feature list and wired through the shared inference-router shape; no individual backend is hardcoded as a required fixture or router dependency, and hm-strata is retired in favor of the shape used by hm-valinor and hm-pyroclast.
amends: [ADR-5cb6a874003a, ADR-430a4f6c58ad]
supersedes: ADR-7e1e79ca0995
ratified: 35d14d62b475
anchor: fd00bd64c84f2a7c0f2dcb4d5fce8451f5795d88
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-27T23:31:51Z
schema: 4
version: 2
---

The feature directory is already absent, while tests/home.nix and tests/llamaswap.nix still use hm-strata as a fixture. That is test hardcoding, not a router requirement: lib/inference-router.nix already provides the shared document-server, per-model unit, keeper, fragment-wiring, and desktop-yielding unit shape, and the feature list drives module discovery.

Retire hm-strata and exercise the same contract with hm-valinor or hm-pyroclast. The single-listener rule in ADR-430a4f6c58ad and the shared unit rule in ADR-5cb6a874003a remain binding, but their hm-strata scopes are amended away. After ratification, remove the strata-specific fixtures, suite imports, ledger entries, and test files; keep shared helpers such as strata-terminal and therock only where another backend still uses them.
