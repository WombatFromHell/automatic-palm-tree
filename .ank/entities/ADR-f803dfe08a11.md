---
id: ADR-f803dfe08a11
type: adr
slug: tack-s-update-decides-what-a-check-verifies-kind
title: tack's update decides what a check verifies; kind and strategy are gone
created: 2026-11-29T05:44:33Z
author: josh@methyl-bazzite
status: accepted
scope:
  - .tack/pins.toml
  - .tack/pins.lock.json
constraint: |
  What an update verifies is tack's decision, not a kind or strategy field in this repo: tack update <pin> resolves the revision .tack/pins.lock.json records, and a pinned revision moves only when someone names the pin.
supersedes: ADR-8b5646b7f78d
ratified: f50e8fcfd8f7
anchor: c6b0db4a545e5d4e472361d128c524cd1d8e6569
verified:
  - by: josh@methyl-bazzite
    at: 2026-11-29T05:44:46Z
schema: 4
version: 2
---
