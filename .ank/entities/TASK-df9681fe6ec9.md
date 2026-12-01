---
id: TASK-df9681fe6ec9
type: task
slug: deploy-methyl-test-and-methyl-nixos-from-their-r
title: deploy methyl-test and methyl-nixos from their recipe-carried subvolume tree
created: 2026-12-01T02:47:05Z
author: josh@methyl-bazzite
status: done
scope:
  - install.sh
  - terraform.sh
  - hosts/methyl-test/**
blocked_by: []
done_criteria: |
  tests/vm-run-push.sh --push methyl-test --boot runs install.sh --stage prepare|terraform|deploy|postdeploy against a blank drive, reproduces hosts/methyl-test/terraform.json on that drive with its subvolume tree included, and the installed generation reaches its login prompt with every declared path mounted inside the drive. The drive is a qcow2 image, so the tier proves the code path rather than a physical disk, and hosts/methyl-nixos/terraform.json declares the same layout, so it adds no proof.
criteria_by: creator
proof:
  - type: test
    ref: vmgate@448fdf1dcd1c
    criteria: eb8a5a86aca0
    via: submitted
schema: 4
version: 6
---

Human work on real hardware. The VM tier already proves the shape (tests/vm-run-push.sh green); this task proves the hosts.
