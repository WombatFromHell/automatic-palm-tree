---
id: TASK-d46efcc70be5
type: task
slug: drop-the-inputs-block-flake-nix-resolves-its-inp
title: "Drop the inputs block: flake.nix resolves its inputs from .tack"
created: 2026-11-29T02:10:30Z
author: josh@methyl-bazzite
status: done
scope:
  - flake.nix
  - lib/default.nix
  - lib/builders.nix
blocked_by: [TASK-251b997cd6d2, TASK-d2779f427aa5]
done_criteria: |
  flake.nix declares no inputs attribute; flakePackages is built from the tack records; `nix flake check` is green, every host config evaluates, and the devShell resolves tack from a pin entry in pins.lock.json
criteria_by: creator
verify: [gate]
proof:
  - type: test
    ref: local/039cb2d206a5@41cca77
    tree: scope/6412e788fc92
    criteria: 3d900b7323f8
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---
