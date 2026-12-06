#!/usr/bin/env bats
# install.sh's terraform stage against the shared fixture: drive resolution (which disk is the
# target, and what is never a target), the one confirmation the stage asks, and recording the
# filesystem identities into the recipe. recipe_repo and friends come from
# tests/install-fixture.bash; no root, no real disk, no eval.
load helpers
load install-fixture

@test "an owned host with no recipe is refused: there is no other layout declaration" {
  dir=$(recipe_repo methyl-nixos '')
  run run_install_in "$dir" --dry-run --stage terraform methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "hosts/methyl-nixos/terraform.json must declare the layout"
  assert_no_call "./terraform.sh"
}

@test "a shared drive whose partitions are still blank is adopted from the drive that has a table" {
  # terraform.sh formats the blank ESP and root, so the host's devices name nothing until it runs.
  # The drive is the one disk here that is neither removable nor the zram swap this script may have
  # added. propyl has no recipe, so this is the flags-mode command.
  printf '' >"$stubs/owned"
  LSBLK_MISSING=1 run run_install --dry-run --stage terraform propyl
  [ "$status" -eq 0 ]
  assert_out "shares /dev/vda"
  assert_out "[dry-run] ./terraform.sh --dry-run --disk /dev/vda"
}

@test "two candidate drives are refused rather than guessed" {
  printf '' >"$stubs/owned"
  LSBLK_MISSING=1 DISKS=$'vda disk 0\nvdb disk 0' run run_install --dry-run --stage terraform methyl
  [ "$status" -eq 2 ]
  assert_out "cannot tell which drive"
  assert_no_call "./terraform.sh"
}

@test "INSTALL_DRIVE names the target when no mount fact can name one" {
  # The VM guest's root is tmpfs, so neither the host's mount names nor blkid identify a drive.
  # The tier passes the drive it made; the whole-disk check in resolve still runs.
  printf '' >"$stubs/owned"
  LSBLK_MISSING=1 INSTALL_DRIVE=/dev/vdb run run_install --dry-run --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_out "shares /dev/vdb"
  assert_out "[dry-run] ./terraform.sh --dry-run --recipe hosts/methyl/terraform.json --disk /dev/vdb --mount /mnt"
}

@test "INSTALL_DRIVE pointing at a partition is refused, not adopted" {
  printf '' >"$stubs/owned"
  printf 'part\n' >"$stubs/disk_type"
  LSBLK_MISSING=1 INSTALL_DRIVE=/dev/vda1 run run_install --dry-run --stage terraform methyl
  [ "$status" -eq 2 ]
  assert_out "/dev/vda1 is not a whole disk"
  assert_no_call "./terraform.sh"
}

@test "a drive presenting as the install ISO is not a candidate even when lsblk calls it a disk" {
  # The VM's ISO presents as /dev/sda: a dos table with iso9660 across the whole drive. It is media,
  # not a drive to install onto, and the only other disk here is the target.
  printf '' >"$stubs/owned"
  LSBLK_MISSING=1 DISKS=$'sda disk 0\nvda disk 0' ISO_SIG=iso9660 run run_install --dry-run --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_out "shares /dev/vda"
}

@test "the install ISO's own devices and the zram swap are never adopted" {
  # The minimal ISO presents as a loop device and a removable sr0; prepare may have added /dev/zram0.
  # None of them is the drive being installed onto, so exactly one candidate remains.
  printf '' >"$stubs/owned"
  LSBLK_MISSING=1 DISKS=$'loop0 loop 0\nsr0 rom 1\nzram0 disk 0\nvda disk 0' run run_install --dry-run --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_out "shares /dev/vda"
}

@test "a drive that already has partitions is still a whole drive" {
  # lsblk lists the disk and every partition it holds, so the check must look at the disk line
  # only: an installed drive is exactly the case terraform.sh is supposed to adopt.
  printf 'disk\npart\npart\n' >"$stubs/disk_type"
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "mounted from"
}

# A recipe run records nothing itself: install.sh's terraform stage writes the filesystem identities
# into the recipe, after the reproduction and its checks came back clean, so a run that failed leaves
# the recipe untouched.
@test "the terraform stage records the identities into the recipe after the run and its checks" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TF_ROOT_DEVICE="$root_dev" run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_calls "./terraform.sh --record --recipe hosts/methyl-nixos/terraform.json --disk /dev/vda --mount /mnt" 1
  # Recording is the stage's last act, so it follows the run that mounted the root.
  [ "$(grep -n -- '--record' "$calls" | cut -d: -f1)" -gt "$(grep -n -- ' --mount' "$calls" | head -1 | cut -d: -f1)" ]
  assert_out "recorded the filesystem identities into hosts/methyl-nixos/terraform.json"
}

# A dry run writes nothing anywhere, so it records nothing.
@test "a dry-run terraform stage records nothing" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TF_ROOT_DEVICE="$root_dev" run run_install_in "$dir" --dry-run --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "--record"
}

# A run that reported a failure left a layout that is not the recipe's; recording it would hand the
# operator a recipe describing the wrong drive.
@test "a failing terraform run records nothing" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TF_EXIT=1 TF_ROOT_DEVICE="$root_dev" INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 2 ]
  assert_no_call "--record"
}

# A recipe that already carries the identities names every filesystem, so there is nothing to record
# and the stage says nothing about it.
@test "a recipe that already carries uuids is not recorded again" {
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  TF_ROOT_DEVICE="$root_dev" run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "--record"
  assert_no_out "recorded the filesystem identities"
}

# A host with no recipe has nothing to record: its layout comes from flags, not from a file.
@test "a host with no recipe records nothing" {
  printf '' >"$stubs/owned"
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo propyl-nixos "")
  TF_ROOT_DEVICE="$root_dev" run run_install_in "$dir" --stage terraform propyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "--record"
  assert_no_out "recorded the filesystem identities"
}

# One declared UUID used to be enough to skip recording for the whole recipe, so the entry that
# lacked one never got an identity and deploy accepted the file anyway.
@test "a recipe carrying a UUID on one entry is still recorded for the entry that lacks one" {
  printf '' >"$stubs/owned"
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"esp","uuid":"77ED-D9E9","fs":"vfat","size":"8M","mount":"/boot"},{"name":"root","fs":"ext4","size":"rest","mount":"/"}]}')
  INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_call "--record"
  assert_out "recorded the filesystem identities"
}

# One prompt for the whole stage, asked only when the drive is about to change. --verify is the
# verdict (read-only), and the answer is carried to terraform.sh as --force, so the stage never asks
# twice and a drive that already matches is never asked about (ADR-ca72f792db52, ADR-b77ec913151f).
@test "terraform asks once for the whole stage, and nothing touches the drive until it is answered" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TF_VERIFY_EXIT=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "terraform will change /dev/vda"
  assert_out "needs a confirmation and there is no terminal"
  # The only terraform.sh call is the verdict; the destructive run never happened.
  assert_calls "./terraform.sh" 1
  assert_call "./terraform.sh --verify"
  assert_no_call "--force"
  assert_no_call "mkfs"
  assert_no_call "^mount /dev"
}

# A drive the verdict says is already the recipe's is not a destructive stage, so there is nothing to
# answer and the run adopts what the drive holds.
@test "terraform asks nothing when the drive already matches the recipe" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_out "terraform will change"
  assert_out "mounted from the layout hosts/methyl-nixos/terraform.json declares"
}

# The one yes the stage got is the permission for every destructive step inside it, so terraform.sh
# is run --force and asks for nothing itself.
@test "terraform carries a drive that needs changing to terraform.sh forced" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  printf '/mnt\n' >"$stubs/mounted_at"
  TF_VERIFY_EXIT=1 INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "terraform will change /dev/vda"
  assert_out "(forced)"
  assert_call "./terraform.sh --force --recipe hosts/methyl-nixos/terraform.json --disk /dev/vda --mount /mnt"
}

@test "terraform --dry-run prints the recipe command and writes nothing" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  run run_install_in "$dir" --dry-run --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "[dry-run] ./terraform.sh --dry-run --recipe hosts/methyl-nixos/terraform.json --disk /dev/vda --mount /mnt"
  assert_no_call "mkfs"
}

# A second run of the same recipe: the verdict says satisfied, so the stage asks nothing and the run
# adopts what the drive already holds instead of rebuilding it.
@test "terraform runs terraform.sh again on an installed layout, which adopts rather than rebuilds" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "mounted from the layout hosts/methyl-nixos/terraform.json declares"
  # The verdict, then the run, then the fold of the recipe onto the drive it just laid out.
  assert_calls "./terraform.sh" 3
}

# propyl is the host with no recipe, so these four are the flags-mode path: the host's own mounts name
# the partitions, and terraform.sh takes a filesystem and two device paths.
@test "terraform on a shared drive runs terraform.sh and never disko" {
  printf '' >"$stubs/owned"
  run run_install --dry-run --stage terraform propyl
  [ "$status" -eq 0 ]
  assert_out "[dry-run] ./terraform.sh --dry-run --disk /dev/vda --mount /mnt --root-fs ext4"
  assert_no_call "disko --mode"
  assert_no_call "mkfs"
}

@test "terraform on a shared drive adopts the signed partitions and mounts the declared root" {
  printf '' >"$stubs/owned"
  INSTALL_FORCE=1 run run_install --stage terraform propyl
  [ "$status" -eq 0 ]
  # Both partitions carry a signature, so nothing is formatted and only the root is mounted.
  assert_no_call "mkfs"
  # The root and the ESP are both mounted: deploy writes the boot loader into the ESP.
  assert_call "^mount -t ext4 -o noatime /dev/vda2 /mnt$"
  assert_call "^mount -t vfat -o fmask=0077,dmask=0077 /dev/vda1 /mnt/boot$"
  assert_no_call "disko --mode"
  assert_out "mounted from the partitions propyl declares"
}

@test "terraform on a shared drive refuses to format a blank partition with nobody to ask" {
  printf '' >"$stubs/owned"
  ROOT_TYPE='' run run_install --stage terraform propyl
  [ "$status" -eq 2 ]
  assert_out "needs a confirmation and there is no terminal"
  assert_no_call "mkfs"
  assert_no_call "^mount /dev"
}

# The stage refuses before terraform.sh ever runs, so a device the host cannot resolve never gets a
# filesystem invented for it. terraform.bats covers that refusal itself.
@test "terraform on a shared drive refuses a blank partition the host names by UUID" {
  printf '' >"$stubs/owned"
  printf '/dev/disk/by-uuid/1234\n' >"$stubs/root_device"
  ROOT_TYPE='' run run_install --stage terraform propyl
  [ "$status" -eq 2 ]
  assert_out "needs a confirmation and there is no terminal"
  assert_no_call "./terraform.sh"
  assert_no_call "^mount /dev"
}

@test "terraform fails when the target store never got mounted" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TF_VERIFY_EXIT=0 TF_EXIT=1 INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "terraform left /mnt unmounted"
}

# A failing terraform.sh can leave the root mounted from a layout that is not the recipe's -- stale
# superblocks under a fresh table is exactly that. The stage must not report ok.
@test "terraform reports failure even when the root stayed mounted" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  printf '/mnt\n' >"$stubs/mounted_at"
  TF_VERIFY_EXIT=0 TF_EXIT=1 INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "terraform.sh reported a failure"
  assert_no_out "terraform ok"
}

@test "a shared host with a recipe is terraformed from the recipe, not from its mounts" {
  printf '' >"$stubs/owned"
  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"esp","fs":"vfat","size":"8M","mount":"/boot"},{"name":"nixos","fs":"ext4","size":"rest","mount":"/"}]}')
  run run_install_in "$dir" --dry-run --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_out "[dry-run] ./terraform.sh --dry-run --recipe hosts/methyl/terraform.json --disk /dev/vda --mount /mnt"
  assert_no_out "--root-fs"
}

# The recipe and the host fact must agree about who owns the drive. A recipe claiming a drive this
# host does not own is refused before any write.
@test "a recipe whose owns disagrees with flakeHost.ownsWholeDisk refuses before any write" {
  printf '' >"$stubs/owned"
  dir=$(recipe_repo methyl '{"owns": true, "partitions": []}')
  run run_install_in "$dir" --stage terraform methyl
  [ "$status" -eq 2 ]
  assert_out "ownsWholeDisk is false"
  assert_no_call "./terraform.sh"
  assert_no_call "mkfs"
}

# `builtins.toString` of a bool is `1` for true and `""` for false, so a shared host answers with an
# empty line. methyl's committed recipe says owns=false, and that empty line is what it has to agree
# with — the suite pins the file in the tree so it can never drift from what install.sh acts on.
@test "methyl's committed recipe agrees with a host whose ownsWholeDisk Nix prints as empty" {
  printf '' >"$stubs/owned"
  dir=$(recipe_repo methyl "$(cat "$repo/hosts/methyl/terraform.json")")
  run run_install_in "$dir" --dry-run --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_no_out "ownsWholeDisk"
  assert_out "--recipe hosts/methyl/terraform.json"
  assert_no_out "--root-fs"
}
