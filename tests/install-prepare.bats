#!/usr/bin/env bats
# install.sh's prepare stage against the shared fixture: which drive is the target (and what is
# never a target), the partition-table-unchanged contract, and the zram offer. Stubs and
# run_install come from tests/install-fixture.bash; no root, no real disk, no eval.
load helpers
load install-fixture

@test "prepare --dry-run runs nothing and leaves the partition table alone" {
  run run_install --dry-run --stage prepare methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "partition table unchanged"
  assert_no_call "mkfs"
  assert_no_call "nixos-install"
  assert_no_call "mkswap"
}

@test "prepare accepts a shared drive and reads the host's mounts, not a disko device" {
  printf '' >"$stubs/owned"
  run run_install --dry-run --stage prepare methyl
  [ "$status" -eq 0 ]
  assert_out "shares /dev/vda"
  assert_call "fileSystems"
  assert_no_call "disko.devices.disk"
  assert_out "partition table unchanged"
}

@test "prepare refuses a device that is not a whole disk" {
  printf 'part\n' >"$stubs/disk_type"
  run run_install --dry-run --stage prepare methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "not a whole disk"
}

@test "prepare refuses when the machine has no real drive to adopt" {
  # The host names a partition that is not here, and the only block devices are the ones that are
  # not a drive to install onto: terraform.sh would have nothing to adopt.
  printf '' >"$stubs/owned"
  LSBLK_MISSING=1 DISKS='' run run_install --stage prepare methyl
  [ "$status" -eq 2 ]
  assert_out "cannot tell which drive"
  assert_no_call "./terraform.sh"
}

@test "prepare aborts if the partition table moved during the run" {
  DD_MUTATE=1 run run_install --dry-run --stage prepare methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "must never happen"
}

@test "low memory is offered as zram, and a refused offer stops the stage" {
  # bats closes stdin, so confirm() cannot ask: the refusal path is what a scripted run takes.
  run run_install --stage prepare methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "needs a confirmation and there is no terminal"
  assert_no_call "mkswap"
}

@test "forced prepare adds zram when RAM is short" {
  INSTALL_FORCE=1 run run_install --stage prepare methyl-nixos
  [ "$status" -eq 0 ]
  # disksize is a sysfs knob; writing the block device itself reports ENOSPC and leaves no swap.
  assert_call "^tee /sys/block/zram0/disksize"
  assert_no_call "^tee /dev/zram0"
  assert_call "^mkswap /dev/zram0"
  assert_call "^swapon /dev/zram0"
  assert_out "partition table unchanged"
}

# zram is RAM-backed: bytes swapped into it are bytes the caller's memory cap still counts, so a
# caller that caps the guest (tests/vm-shell-push-probe.sh, at MemoryMax=1300M) must not spill there.
@test "INSTALL_ZRAM=0 skips zram, so a capped guest does not swap into RAM" {
  INSTALL_ZRAM=0 INSTALL_FORCE=1 run run_install --stage prepare methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "zram0"
  assert_out "zram skipped"
  assert_out "partition table unchanged"
}
