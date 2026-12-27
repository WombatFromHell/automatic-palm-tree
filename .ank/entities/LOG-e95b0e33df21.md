---
id: LOG-e95b0e33df21
type: log
title: "TDD clauses: (1) inputs.pi declares pi-bolt-v{version} and a full-tag pi-bolt-linux-x64.tar.gz URL,"
created: 2026-12-27T23:02:45Z
author: josh@methyl-bazzite
scope:
  - features/hm-pi/_package.nix
  - .tack/pins.toml
about: TASK-0b917f0e3ce5
seq: 3
schema: 4
version: 1
---

 with lock version/hash resolved; (2) package version/hash/platform come from tack and mainProgram is pi; (3) install exposes bin/pi and bin/pi-start, preserves required runtime resources, removes docs/assets/examples, and patches the ELF; (4) fixture home installs one unwrapped package at the pinned version; (5) targeted build and smoke checks pass. Reading: the existing fixed-pin sha256 is archive integrity; no separate SHA256SUMS input.
