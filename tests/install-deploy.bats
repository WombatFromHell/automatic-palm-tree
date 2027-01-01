#!/usr/bin/env bats
# install.sh's deploy and postdeploy stages against the shared fixture: UUID/label resolution, the
# verify-before-install contract, the staging-mount set, zram ordering, and the password handoff.
# Stubs, run_install, recipe_repo and friends come from tests/install-fixture.bash; no root, no
# real disk, no eval.
load helpers
load install-fixture

# A recipe that declares no UUID names filesystems by label, and a label is unique only within one
# drive: two partitions can answer to it. The terraform stage records the identities into the recipe,
# so deploy refuses until the recipe carries them.
@test "deploy refuses a recipe that declares no filesystem UUID" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "hosts/methyl-nixos/terraform.json"
  assert_out "UUID"
  assert_out "terraform.json"
  # Nothing was installed, and the drive was not even asked about.
  assert_no_call "nixos-install"
  assert_no_call "./terraform.sh --verify"
}

# The gate is per entry, not "any uuid present": a recipe carrying an identity on one partition and
# none on another still names the second one by label, and a label is unique only within one drive.
@test "deploy refuses a recipe whose mount declares no UUID, naming that entry" {
  printf '' >"$stubs/owned"
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"esp","uuid":"77ED-D9E9","fs":"vfat","size":"8M","mount":"/boot"},{"name":"root","fs":"ext4","size":"rest","mount":"/"}]}')
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl
  [ "$status" -eq 2 ]
  assert_out "root"
  assert_out "UUID"
  assert_no_call "nixos-install"
}

# `uuid: ""` is the recipe saying "no identity declared" — lib/filesystems.nix and terraform.sh both
# read an empty string that way, and a blank uuid names nothing — so deploy has to refuse it and the
# terraform stage has to record it. A partition NixOS never mounts owes no identity: refusing one
# would block an install that mounts nothing by its label.
@test "an entry declaring an empty UUID is no identity; an unmounted entry owes none" {
  printf '' >"$stubs/owned"
  printf '1\n' >"$stubs/mounted"

  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"esp","uuid":"77ED-D9E9","fs":"vfat","size":"8M","mount":"/boot"},{"name":"root","uuid":"","fs":"ext4","size":"rest","mount":"/"}]}')
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl
  [ "$status" -eq 2 ]
  assert_out "root"
  assert_no_call "nixos-install"

  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"esp","uuid":"77ED-D9E9","fs":"vfat","size":"8M","mount":"/boot"},{"name":"root","uuid":"010d848c-ded5-4ac1-9e25-e1429f48a1b6","fs":"ext4","size":"rest","mount":"/"},{"name":"data","fs":"ext4","size":"8M","mount":""}]}')
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl
  [ "$status" -eq 0 ]
  assert_call "nixos-install"
}

# Folded in, deploy runs: the recipe names one filesystem, and the verdict still decides whether the
# drive needs changing.
@test "deploy runs from a recipe whose mounts carry UUIDs" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "^nixos-install --flake"
  assert_call "./terraform.sh --verify"
}

@test "deploy installs a system someone else built, when one is handed to it" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 INSTALL_SYSTEM=/nix/store/abc-nixos-system-methyl-nixos \
    run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  # The VM tier builds on the host and hands the closure over, so the guest never builds. That is
  # what keeps a flake evaluation off a machine with no spare RAM.
  assert_call "^nixos-install --system /nix/store/abc-nixos-system-methyl-nixos"
  assert_no_call "^nixos-install --flake"
}

@test "deploy adds zram before the build starts when RAM is short" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  # The build is what overflows the ISO's RAM, so the swap device has to exist before it, not after.
  [ "$(grep -n '^swapon /dev/zram0' "$calls" | cut -d: -f1)" -lt "$(grep -n '^nixos-install' "$calls" | cut -d: -f1)" ]
}

@test "deploy leaves an existing zram device alone" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  ZRAM=zram INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "^swapon"
  assert_no_call "^mkswap"
}

@test "deploy verifies the drive against the recipe before it installs" {
  printf '' >"$stubs/owned"
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"nixos","uuid": "e7b0e010-10bf-4984-b941-5c7c182d1b74", "fs":"ext4","size":"rest","mount":"/"}]}')
  INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform methyl
  [ "$status" -eq 0 ]
  assert_call "--recipe hosts/methyl/terraform.json --disk /dev/vda --mount /mnt"
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl
  [ "$status" -eq 0 ]
  assert_call "./terraform.sh --verify --recipe hosts/methyl/terraform.json --disk /dev/vda"
  assert_call "nixos-install --flake .#methyl --root /mnt --no-root-passwd"
}

# The same precondition on the host that owns its whole drive: the recipe committed in the tree is
# what deploy checks against.
@test "deploy verifies an owned drive against the recipe the layout was built from" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "./terraform.sh --verify --recipe hosts/methyl-nixos/terraform.json --disk /dev/vda"
  assert_call "nixos-install --flake .#methyl-nixos --root /mnt --no-root-passwd"
}

@test "deploy refuses when the drive no longer matches the recipe" {
  printf '' >"$stubs/owned"
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl '{"owns": false, "partitions": [{"name":"nixos","uuid": "e7b0e010-10bf-4984-b941-5c7c182d1b74", "fs":"ext4","size":"rest","mount":"/"}]}')
  TF_VERIFY_EXIT=1 INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl
  [ "$status" -eq 2 ]
  assert_out "no longer matches hosts/methyl/terraform.json"
  assert_no_call "nixos-install"
}

@test "deploy refuses before terraform" {
  INSTALL_FORCE=1 run run_install --stage deploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "deploy needs terraform first"
  assert_no_call "nixos-install"
}

@test "deploy accepts a shared drive: the store is inside the root partition mounted at /mnt" {
  # A shared drive has no separate store mount -- terraform.sh mounts the host's root partition at
  # /mnt and nixos-install writes /mnt/nix/store inside it. findmnt does not answer for /mnt/nix,
  # so deploy has to accept the mount of /mnt itself. propyl has no recipe, so the mounts name the
  # partitions here.
  printf '' >"$stubs/owned"
  INSTALL_FORCE=1 run run_install --stage terraform propyl
  [ "$status" -eq 0 ]
  assert_call "mount -t ext4 -o noatime /dev/vda2 /mnt"
  INSTALL_FORCE=1 run run_install --stage deploy propyl
  [ "$status" -eq 0 ]
  assert_call "nixos-install --flake .#propyl --root /mnt --no-root-passwd"
}

@test "deploy refuses a root mounted from tmpfs, which would build the closure into RAM" {
  printf '/mnt\n' >"$stubs/mounted_at"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TMPFS=1 INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "deploy needs terraform first"
  assert_no_call "nixos-install"
}

# A host's fileSystems is the mount set the installed system reads at boot, so staging has to mount
# that same set. Creating @nix and leaving it unmounted means deploy writes the closure into @, and
# the boot mount of an empty @nix over /nix then hides it: /nix/store empty, stage 2's init missing,
# emergency.target. deploy names the gap instead of installing into it.
@test "deploy refuses a host whose declared tree mounts are not live under the install root" {
  printf '/ /boot /nix /home /var/log /var/cache /var/lib/swap /.snapshots\n' >"$stubs/mount_paths"
  # Only the root is mounted: the store would land inside @, and the tree stays empty.
  printf '/mnt /dev/vda2\n' >"$stubs/mounted_at"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "deploy refused"
  assert_out "/home"
  assert_out "/.snapshots"
  # The refusal comes before the prompt, so nothing installs.
  assert_no_call "nixos-install"
}

# A staging mount set equal to the host's mount set is the state deploy installs into: the closure
# lands in @nix and postdeploy's keys in @home, the same subvolumes boot reads.
@test "deploy accepts a root carrying every mount the host declares" {
  printf '/ /boot /nix /home /var/log /var/cache /var/lib/swap /.snapshots\n' >"$stubs/mount_paths"
  # The staging mount set the host declares: the root, the ESP, and every subvolume of the tree.
  printf '/mnt /dev/vda2\n/mnt/boot /dev/vda1\n' >"$stubs/mounted_at"
  for path in /nix /home /var/log /var/cache /var/lib/swap /.snapshots; do
    printf '/mnt%s /dev/vda2\n' "$path" >>"$stubs/mounted_at"
  done
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "nixos-install --flake .#methyl-nixos --root /mnt --no-root-passwd"
}

@test "deploy installs to the disk-backed mount and takes the caches with it" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage deploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "nixos-install --flake .#methyl-nixos --root /mnt --no-root-passwd"
  # One eval now asks for both substituters and trustedPublicKeys, in one --apply.
  assert_call "--file modules/cache-registry.nix --apply"
  assert_call "r.substituters"
  # The way into the system is postdeploy's job: an install writes the closure and the boot loader,
  # and never a key file or a password.
  assert_no_call "^chown"
  assert_no_call "^nixos-enter"
  assert_out "run --stage postdeploy"
}
