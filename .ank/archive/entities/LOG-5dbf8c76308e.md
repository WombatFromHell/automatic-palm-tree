---
id: LOG-5dbf8c76308e
type: log
title: "Retired: deleted tests/vm-spike.sh, tests/vm-spike-run.sh and tests/vm-spike.nix, plus the"
created: 2026-12-01T03:08:39Z
author: josh@methyl-bazzite
scope:
  - tests/vm-spike.sh
  - tests/vm-spike-run.sh
  - tests/vm-run.sh
  - tests/vm-check.bats
  - tests/vm-lib.bash
  - tests/vm-spike-secrets.env
about: TASK-7d74c87de000
seq: 2
schema: 4
version: 1
---

 tests/vm-check.bats @test that ran the runner (its one assert_status is why tests/vm-check.bats assert ratchets 24 -> 23 in tests/suite-ledger.txt). tests/vm-spike-secrets.env stays: tests/vm-shell-probe.sh and tests/vm-shell-push-probe.sh feed it to chpasswd, so only its header comment changed, which named the deleted vm-spike.nix. Reason: the spike cost 21s and peak 1300 to prove properties tests/vm-run-push.sh already proves — the push run boots sshd, and tests/vm-shell.sh --push mounts the whole repo at /repo, so the drive-copy probe needs no separate boot. TEST_DESIGN.md had no spike entry to delete (grep for vm-spike and spike both empty). Proof so far: tests/run.sh exit 0 in 44s with the adjusted floor. BLOCKER: the task's verifier vmgate cannot run here — tests/vm-run-push.sh refuses while SELinux is Enforcing and sudo -n setenforce 0 needs a password, so a human must run VM_TMP=/var/mnt/data0/temp/flakeroot-tmp tests/vm-run-push.sh.
