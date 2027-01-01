#!/usr/bin/env bats
# install.sh against PATH stubs: which stage runs, what it confirms, what it refuses. No root, no
# real disk, no eval. The destructive contract is the point: nothing reaches the drive until the
# operator says yes to that one step, and prepare must leave the partition table byte-identical.
load helpers

load install-fixture

@test "--help prints usage and exits 0" {
  run run_install --help
  [ "$status" -eq 0 ]
  [[ $output == *"usage:"* ]]
  [[ $output == *"--stage"* ]]
}

@test "no host is refused, with nothing run" {
  run run_install
  [ "$status" -eq 2 ]
  assert_no_call "nix eval"
}

@test "a second positional is refused, not silently overwriting the host" {
  run run_install methyl methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "extra argument methyl-nixos"
  assert_no_call "nix eval"
}

# A comma list is one call running the stages in the order given, so a stage already run is never
# prompted for again by a second invocation.
@test "--stage takes a comma list and runs the stages in the order given" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  TF_ROOT_DEVICE="$root_dev" INSTALL_FORCE=1 run run_install_in "$dir" --stage prepare,terraform methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "prepare ok"
  assert_out "terraform ok"
  [ "$(grep -n 'prepare ok' <<<"$output" | cut -d: -f1)" -lt "$(grep -n 'terraform ok' <<<"$output" | cut -d: -f1)" ]
  assert_no_call "nixos-install"
}

# The list is not a sequence shortcut: terraform,postdeploy writes keys into the installed tree
# without ever running the install.
@test "--stage terraform,postdeploy writes keys without installing anything" {
  printf '1\n' >"$stubs/mounted"
  mkdir -p "$stubs/home/.ssh"
  printf 'ssh-ed25519 AAAAtest josh@laptop\n' >"$stubs/home/.ssh/authorized_keys"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  TF_ROOT_DEVICE="$root_dev" INSTALL_FORCE=1 run run_install_in "$dir" --stage terraform,postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "nixos-install"
  assert_call "^chown"
}

# An unknown name inside the list is refused before any stage runs, so prepare,bogus cannot leave a
# drive half-laid out.
@test "an unknown stage inside a comma list is refused with nothing run" {
  run run_install --dry-run --stage prepare,bogus methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "unknown stage bogus"
  assert_no_call "./terraform.sh"
  assert_no_call "nixos-install"
}

# A blank entry names nothing, which is a typo rather than a stage. A trailing comma is not a blank
# entry: `prepare,` is `prepare`.
@test "--stage with a blank entry is refused" {
  run run_install --dry-run --stage prepare,,terraform methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "not blanks"
  assert_no_call "./terraform.sh"
}

@test "all stops at the first step nobody confirmed, so nothing installs" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  run run_install_in "$dir" methyl-nixos
  [ "$status" -eq 2 ]
  assert_no_call "nixos-install"
  assert_no_call "reboot"
}

@test "all with the override installs, writes keys and passwords, and reboots once root and an admin have passwords" {
  printf '0\n' >"$stubs/mounted"
  printf "root:\$6\$rounds\$abc::\njosh:\$6\$rounds\$abc::\n" >"$stubs/root/mnt/etc/shadow"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "./terraform.sh --force --recipe hosts/methyl-nixos/terraform.json"
  assert_call "^reboot"
}

@test "all refuses the reboot while the installed system has no password" {
  printf '0\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" methyl-nixos
  [ "$status" -eq 2 ]
  assert_call "^nixos-install"
  assert_out "no password for root"
  assert_no_call "^reboot"
}
