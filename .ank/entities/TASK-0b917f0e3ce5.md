---
id: TASK-0b917f0e3ce5
type: task
slug: refactor-hm-pi-for-the-pinned-pi-bolt-release
title: Refactor hm-pi for the pinned Pi-Bolt release
created: 2026-12-27T23:00:52Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-pi/_package.nix
  - .tack/pins.toml
  - tests/home.nix
  - tests/pins.nix
  - .tack/pins.lock.json
blocked_by: []
done_criteria: |
  Declare inputs.pi for the pi-bolt-v* release line with the full-tag archive URL and resolve its lock; install the pinned Pi-Bolt runtime tree with bin/pi and bin/pi-start, remove docs/assets/examples, and update the home/tests contract; targeted build and smoke checks pass.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/91296ad3278f@3541e54
    tree: scope/0bd5dd51398d
    criteria: ac37d359883d
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 10
---

Implementation starts only after ADR-3826ddf1fb1f is ratified. Preserve unrelated workspace changes, including the existing piweb and Pyroclast pin edits.
