#!/usr/bin/env bats
# install.sh's postdeploy stage against the shared fixture: the installed tree's accounts and keys,
# the password handoff (INSTALL_PASSWORDS, chpasswd effect, no secrets in logs), and the
# mounted-root precondition. Stubs, run_install and recipe_repo come from
# tests/install-fixture.bash; no root, no real disk, no eval.
load helpers
load install-fixture

# An osUser the config declares but the installed system has no account for would be chowned by an
# empty uid:gid string. The account list is checked before any key is written.
@test "postdeploy refuses a declared user the installed system has no account for" {
  printf '1\n' >"$stubs/mounted"
  mkdir -p "$stubs/home/.ssh"
  printf 'ssh-ed25519 AAAAtest josh@laptop\n' >"$stubs/home/.ssh/authorized_keys"
  printf 'root:x:0:0::/root:/run/current-system/sw/bin/bash\n' >"$stubs/root/mnt/etc/passwd"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "josh"
  assert_no_call "^chown"
}

@test "postdeploy hands the installer's ssh keys to the users the host declares" {
  printf '1\n' >"$stubs/mounted"
  mkdir -p "$stubs/home/.ssh"
  printf 'ssh-ed25519 AAAAtest josh@laptop\n' >"$stubs/home/.ssh/authorized_keys"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "^chown -R 1000:100" # uid:gid read from the installed system's own passwd
  grep -q 'ssh-ed25519 AAAAtest' "$stubs/root/mnt/home/josh/.ssh/authorized_keys"
  assert_no_call "nixos-install"
}

@test "postdeploy with no installer keys names the password step instead of blocking on it" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "^chown"
  # bats closes stdin, so the password is never asked for: the operator is told the exact command
  # that works against the freshly installed tree, which has no /run/current-system yet.
  assert_no_call "^nixos-enter"
  assert_out "nixos-enter --root /mnt -- passwd root"
  assert_out "nixos-enter --root /mnt -- passwd josh"
}

@test "postdeploy refuses when the host's config has no wheel user" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  ADMIN='' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "no wheel user"
  assert_no_call "^passwd"
}

@test "postdeploy refuses while nothing disk-backed is mounted" {
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "postdeploy needs the installed root mounted"
  assert_no_call "^chown"
}

@test "postdeploy with INSTALL_PASSWORDS sets root and the admin through chpasswd" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  stub_chpasswd
  INSTALL_PASSWORDS=$'root:toortest\njosh:testpass' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "password set for root"
  assert_out "password set for josh"
  assert_call "^nixos-enter --root /mnt -- chpasswd$"
  assert_out_count "password set for" 2
}

# The value must never reach argv (the call log is on the host) or stdout (the serial log is on the
# host): it travels on stdin only.
@test "INSTALL_PASSWORDS never puts a password in the call log or the output" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  stub_chpasswd
  INSTALL_PASSWORDS=$'root:toortest\njosh:testpass' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_call "toortest"
  assert_no_call "testpass"
  assert_no_out "toortest"
  assert_no_out "testpass"
}

# Only accounts the host declares may be given a password: an env file is operator input, not a
# licence to create access for someone the config never named.
@test "INSTALL_PASSWORDS refuses an account the host does not declare" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  stub_chpasswd
  INSTALL_PASSWORDS=$'root:toortest\nmallory:hunter2' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "mallory"
  assert_no_call "^nixos-enter"
}

# A passwords file is operator input, and a comment in it is documentation, not an account. The VM
# tier's fixture file carries a header line, so reading every line as a pair refuses the run.
@test "INSTALL_PASSWORDS ignores comment lines" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  stub_chpasswd
  INSTALL_PASSWORDS=$'# fake fixture credentials - not secrets\nroot:toortest\njosh:testpass' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_out "password set for root"
  assert_out "password set for josh"
  assert_no_out "postdeploy refused"
}

# The reboot guard reads the installed shadow, so a password supplied through the environment is
# what lets the run reach the boot step instead of stopping at "no password for root".
@test "passwords from INSTALL_PASSWORDS satisfy the reboot guard" {
  printf '1\n' >"$stubs/mounted"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  stub_chpasswd
  INSTALL_PASSWORDS=$'root:toortest\njosh:testpass' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy,reboot methyl-nixos
  [ "$status" -eq 0 ]
  assert_no_out "no password for"
  assert_call "^reboot"
}

# A username's `.` is a regex metacharacter, not a literal dot: `jo.sh` must not match `joXsh`.
@test "reboot guard does not credit a metachar username with another account's password" {
  dir=$(recipe_repo methyl-nixos "$(uuid_recipe)")
  printf 'root:hash::\njoXsh:hash::\njo.sh:!::\n' >"$stubs/root/mnt/etc/shadow"
  ADMIN='jo.sh' INSTALL_FORCE=1 run run_install_in "$dir" --stage reboot methyl-nixos
  [ "$status" -eq 2 ]
  assert_out "no password for jo.sh"
  assert_no_call "^reboot"
}

@test "postdeploy reads the metachar username's own passwd entry, not a lookalike's" {
  printf '1\n' >"$stubs/mounted"
  mkdir -p "$stubs/home/.ssh"
  printf 'ssh-ed25519 AAAAtest josh@laptop\n' >"$stubs/home/.ssh/authorized_keys"
  printf 'joXsh:x:9999:999::/home/joXsh:/run/current-system/sw/bin/fish\njo.sh:x:1000:100::/home/jo.sh:/run/current-system/sw/bin/fish\n' >"$stubs/root/mnt/etc/passwd"
  dir=$(recipe_repo methyl-nixos "$(owned_recipe)")
  OS_USERS='jo.sh' INSTALL_FORCE=1 run run_install_in "$dir" --stage postdeploy methyl-nixos
  [ "$status" -eq 0 ]
  assert_call "^chown -R 1000:100"
  assert_no_call "^chown -R 9999:999"
}
