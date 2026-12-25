---
id: LOG-5a6d16f8b8f9
type: log
title: probe on methyl-bazzite (RX 9070 XT, gfx1201) exits 0 from the built package
created: 2026-12-25T08:05:45Z
author: josh@methyl-bazzite
scope:
  - hosts/methyl-bazzite.nix
about: TASK-0bae2d38d29b
seq: 2
schema: 4
version: 1
---

 /nix/store/2b0ndsjchkcfzbynxkh5ws2ywkj02dbh-pyroclast-0.5.10/bin/pyroclast, card free (qwen4 stopped for the run, restarted after):
GPU            AMD Radeon RX 9070 XT (gfx1201, RDNA 4) | 15.7 of 15.9 GiB free by HIP's count
matrix units   data order as assumed
tiny numbers   f16 numbers below 0.00006 count in products
largest block  15 GiB in one allocation
1000 launches  0.86 us each to queue, 3.22 us each end to end
mailbox trip   4.85 us for GPU -> CPU -> GPU plus the next launch, 500 in one submission
Q8 GEMV        603 GB/s with 4 rows per wave (596-603 across 4/8/16 rows)
d_gemv_*       558-593 GB/s across shapes 768..12288, t1/t4
x_mx1/x_mx2    551/543 GB/s
p_gemm         53.3/53.6 T mult-adds/s (K 3072 N 18432; K 4096 N 3072)
PCIe to GPU    28.8 GB/s
Note: the first probe run panicked at hip.rs:241 (hipMalloc OOM, 2409.8 MiB) with pyroclast-server@qwen4 resident (~14 GiB VRAM); with the card free it passes clean.
Host: hm-pyroclast in methyl-bazzite's feature list (8c9afcc), pyroclast.router.enable = true; the router fragment renders qwen4/muse/nemo entries from ~/.config/pyroclast documents.
Smoke chat: two completions through pyroclast-server@qwen4 on 127.0.0.1:9937 generated tokens (104-192 tok/s, coherent output, 84K-token prompt processed). Criterion wording predates the shipped design: there is no features.pyroclast.model option and no 'main' instance — a model is a userspace document (~/.config/pyroclast/<name>.json), the radiance pattern (features/hm-pyroclast/home.nix), and instances are named by document (qwen4, nemo, muse).
