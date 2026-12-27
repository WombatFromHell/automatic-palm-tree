---
id: ADR-35a33ebfa9d1
type: adr
slug: unify-inference-document-parsing-behind-a-python
title: Unify inference document parsing behind a Python app
created: 2026-12-26T23:15:57Z
author: josh@methyl-bazzite
status: accepted
scope:
  - lib/inference-router.nix
  - features/hm-valinor/_server.nix
  - features/hm-pyroclast/_server.nix
  - features/hm-valinor/_router.nix
  - features/hm-pyroclast/_router.nix
  - features/hm-valinor/SETUP.md
  - features/hm-pyroclast/SETUP.md
  - tests/valinor.nix
  - tests/pyroclast.nix
  - lib/inference-router.py
  - tests/inference-router-test.py
constraint: |
  One shared Python app/parser owns inference document parsing; YAML is first-class, JSON remains a compatibility format, and backend code supplies only execution or routing policy.
ratified: ed5dbd137ea0
anchor: 66eda181a1e057eab4e85e35cc0a128e88be7eb8
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-26T23:17:48Z
  - by: josh@methyl-bazzite
    at: 2026-12-26T23:45:12Z
schema: 4
version: 4
---

The prospective app is the canonical parser behind mkDocServer and, in a later slice, the Valinor and Pyroclast fragment writers. It is not a new fragment format for llama-swap itself.

Format and discovery: .yaml is the first-class document format; .json remains supported for existing Strata and current Valinor/Pyroclast documents. Writers discover both. If the same instance stem has both .yaml and .json, that is an error rather than silently choosing one. Runtime parsing uses Python's json module for JSON and PyYAML safe_load for YAML, packaged with the repository's python3.withPackages pattern.

Document contract: the top level is a mapping. model is a required non-empty string. port is optional; a positive integer (not a boolean) overrides the caller default, and any other value uses the default. serveArgs is optional and must be an array of strings; YAML also accepts a command string, parsed with `shlex.split` (shell-like quoting, no shell expansion), while JSON requires an array. env is optional and must be a mapping with string keys and scalar values, exported as key=value; nested values are rejected. engine:<path> arguments resolve relative to the engine executable's directory. The engine command receives --model, --port, document serveArgs, then global extra arguments, preserving each backend's command prefix. Invalid runtime documents fail with the document path; fragment writers retain their log-and-skip behavior so one bad document does not remove other models.

Feature-specific setup and pre-exec shell hooks remain in thin launchers; they must not become a second document parser. The context-capabilities fragment fix remains a separate later task.
