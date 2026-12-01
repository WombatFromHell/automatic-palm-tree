---
id: ADR-3f81ee4cd775
type: adr
slug: the-loop-that-parses-a-flag-owns-its-value
title: The loop that parses a flag owns its value
created: 2026-12-01T21:07:46Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/hm-njust/nix.just
constraint: |
  A recipe that builds one command pairs a value-consuming flag with its value at the loop that parses it; a recipe that fans flags out to several clients refuses such a flag instead of forwarding it bare.
ratified: 2a2af21c8370
anchor: 8f86557f18a673e10fc34850c36d09819d191723
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-01T21:27:29Z
schema: 4
version: 2
---

Measured on main (b7a747d): njust os-build --system x86_64-linux --dry-run evaluates
nixosConfigurations.x86_64-linux -- the flag's value became the target -- and sends --system bare
to nix build. njust sweep --max forwards --max to all five steps, so nix-env, nix-collect-garbage
and nix-store each get a flag with no value; njust sweep -k 3 dies on the duration guard.

Both are the same shape as TASK-a86f: the pairing of a flag and its value is decided by the loop
that reads it, not by the client it eventually reaches. _deploy pairs the flags nix build takes a
value for, so a value never becomes the target; sweep hands flags to five different clients whose
flag grammars differ, so a flag with a value has no meaning there and must be refused by name.

Not superseding ADR-34e0, which is about how a value is spelled once it is forwarded.
