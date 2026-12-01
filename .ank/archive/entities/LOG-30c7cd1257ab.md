---
id: LOG-30c7cd1257ab
type: log
title: "drive probe answers from inside the drive: findmnt -r -n -o SOURCE, subvolume read off"
created: 2026-12-01T08:17:21Z
author: josh@methyl-bazzite
scope:
  - tests/vm-check.bats
  - tests/vm-shell-push-probe.sh
  - tests/vm-run-push.sh
  - tests/vm-shell.sh
  - tests/vm-lib.bash
about: TASK-34fb408f28a9
seq: 2
schema: 4
version: 1
---

 <device>[/@name] the way terraform.sh --emit reads it, because the kernel normalises fstab's subvol=@name to subvol=/@name in the mount options; vm_serial_login answers the drive console (second fifo writer, username re-typed until echoed, VM_SERIAL_PROBE + wait marker); vm_guest_cap_mb 1300->2200 for the erofs store-image pack measured at 1919MB; push headroom derived from the cap the run scopes at. vmgate green: 16/16, DRIVE OK every declared mount live, peak 2023 <= 2264
