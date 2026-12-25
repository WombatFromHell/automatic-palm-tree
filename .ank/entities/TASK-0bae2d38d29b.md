---
id: TASK-0bae2d38d29b
type: task
slug: enable-hm-pyroclast-on-methyl-bazzite-after-pyro
title: Enable hm-pyroclast on methyl-bazzite after pyroclast probe passes on gfx1201
created: 2026-12-25T05:09:55Z
author: josh@methyl-bazzite
status: done
scope:
  - hosts/methyl-bazzite.nix
blocked_by: [TASK-621a4372ebc9]
done_criteria: |
  `pyroclast probe` run from the built package exits 0 on methyl-bazzite's RX 9070 (output logged on the task), and the host deploys with hm-pyroclast in the feature list and features.pyroclast.model set to a downloaded qwen4-3bit dir; a smoke chat generates tokens with pyroclast-server@main active under llama-swap
criteria_by: creator
verify: [gate]
proof:
  - type: test
    ref: local/2588e6e51c09@8c9afcc
    tree: scope/be50cd063d1c
    criteria: "991146606e37"
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---

Gated on the probe: upstream marks RDNA4 experimental, so if `pyroclast probe` fails on
gfx1201, release with the reason and do not enable — the module stays for a card/upstream
that works. Download per SETUP.md (qwen4-3bit, 28.8 GiB in two GGUF files, into
/var/mnt/data0/models — data1 is 94% full, data0 has 1 TB free); with 30 GiB of RAM the
weights plus runtime barely fit, so HARDWARE.md's "32 GB and an SSD" tier is the safety
net. Router on (hm-llamaswap is already in the host's feature list) so idle unload
reclaims the memory between chats.
