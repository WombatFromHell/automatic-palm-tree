---
id: TASK-df9681fe6ec9
type: task
slug: deploy-methyl-test-and-methyl-nixos-from-their-r
title: deploy methyl-test and methyl-nixos from their recipe-carried subvolume tree
created: 2026-12-01T02:47:05Z
author: josh@methyl-bazzite
status: open
scope:
  - install.sh
  - terraform.sh
  - hosts/methyl-test/**
blocked_by: []
done_criteria: |
  install.sh --stage prepare|terraform|deploy|postdeploy reproduces hosts/methyl-test/terraform.json on its own drive, subvolume tree included, and the installed host boots to multi-user with every declared path mounted. methyl-test is the smaller closure and tests/vm-run-push.sh already proves it bootable, and hosts/methyl-nixos/terraform.json declares the same layout, so deploying it adds no proof. No verifier covers a real drive, so the proof is the deploy log and the boot it answers; --force is not the proof.
criteria_by: creator
schema: 4
version: 3
---

Human work on real hardware. The VM tier already proves the shape (tests/vm-run-push.sh green); this task proves the hosts.
