#!/usr/bin/env bash
# Sourced, never run: the install suites load this fixture; $repo and $stubs come from
# helpers.bash, so shellcheck cannot see either use from inside this file.
# shellcheck disable=SC2034,SC2154
#
# Shared fixture for the install suites: setup() replaces helpers.bash's (load this after
# helpers) and fills PATH stubs that answer install.sh's reads — nix eval, lsblk, awk, dd,
# findmnt, sfdisk, blkid, jq, mkfs, mkdir, mount, getent, grep, install — from files, so no
# root, no real disk, no eval. run_install runs install.sh against them.
setup() {
  harness_stub_dir
  # ownsWholeDisk arrives as `builtins.toString` prints it: `1` for true, empty for false.
  printf '1\n' >"$stubs/owned"
  printf 'disk\n' >"$stubs/disk_type"
  printf '0\n' >"$stubs/mounted"
  printf '' >"$stubs/mounted_at"
  printf 'table\n' >"$stubs/table"
  printf '0\n' >"$stubs/dd_calls"
  # One eval of the host config answers five facts: who owns the drive, what its mounts name, and
  # where it mounts them. The suite answers them from files, not by evaluating.
  printf '/dev/disk/by-label/nixos\n' >"$stubs/root_device"
  printf 'ext4\n' >"$stubs/root_fs"
  printf '/dev/disk/by-label/boot\n' >"$stubs/esp_device"
  # The mount paths the host's config declares, on one line. `/` and `/boot` is the set a host whose
  # root filesystem holds no subvolumes declares; a suite that wants a btrfs tree overrides this.
  printf '/ /boot\n' >"$stubs/mount_paths"

  stub nix <<EOF
#!/usr/bin/env bash
echo "nix \$*" >> "$calls"
args="\$*"
store=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    --store) store="\$2"; shift 2 ;;
    *) shift ;;
  esac
done
case "\$args" in
  *ownsWholeDisk*)  printf '%s\n%s\n%s\n%s\n%s\n' "\$(cat "$stubs/owned")" "\$(cat "$stubs/root_device")" "\$(cat "$stubs/root_fs")" "\$(cat "$stubs/esp_device")" "\$(cat "$stubs/mount_paths")" ;;
  *osUsernames*)    printf '%s\n' "\${OS_USERS-josh}" ;;
  *adminUsernames*) printf '%s\n' "\${ADMIN-josh}" ;;
  *--apply*)        printf '%s\n%s\n' 'https://cache.example/x' 'cache.example:2' ;;
  *substituters*)   printf 'https://cache.example/x\n' ;;
  *trustedPublicKeys*) printf 'cache.example:2\n' ;;
  *) exit 1 ;;
esac
EOF

  stub lsblk <<EOF
#!/usr/bin/env bash
echo "lsblk \$*" >> "$calls"
# /dev/zram0 is absent unless the suite says it is there, so the zram branch is deterministic.
case "\$*" in
  */dev/zram0*) printf '%s\n' "\${ZRAM:-}" ;;
  *NAME,TYPE,RM*) printf '%s\n' "\${DISKS-vda disk 0}" ;;
  *PKNAME*)
    # A device the host declares that this machine does not have: lsblk exits non-zero, which is
    # exactly the read install.sh must survive in order to name the missing device.
    if [ "\${LSBLK_MISSING:-0}" = 1 ]; then exit 2; fi
    printf 'vda\n' ;;
  *) cat "$stubs/disk_type" ;;
esac
EOF

  # The ISO's RAM budget is what decides whether zram is offered; /proc/meminfo is stubbed so the
  # branch does not depend on how much the test machine happens to have free. install.sh's
  # passwd/shadow lookups use awk for exact field matching, so other invocations pass through
  # to the real awk rather than answering with the meminfo number.
  awk_real=$(command -v awk)
  stub awk <<EOF
#!/usr/bin/env bash
echo "awk \$*" >> "$calls"
case "\$*" in
  *MemAvailable*) printf '%s\n' "\${MEM_AVAIL:-3145728}" ;;
  *)
    # The passwd/shadow lookups read $root/etc/*, which lives in the stub tree, not on /mnt.
    args=()
    for a in "\$@"; do case "\$a" in /mnt*) args+=("$stubs/root\$a") ;; *) args+=("\$a") ;; esac; done
    exec "$awk_real" "\${args[@]}" ;;
esac
EOF

  # dd is what reads the partition table, so the stub is where a mid-run change can be faked.
  stub dd <<EOF
#!/usr/bin/env bash
echo "dd \$*" >> "$calls"
n=\$(cat "$stubs/dd_calls")
printf '%s\n' "\$((n + 1))" > "$stubs/dd_calls"
if [ "\$DD_MUTATE" = 1 ] && [ "\$n" != 0 ]; then echo changed-table; else cat "$stubs/table"; fi
EOF

  # The scratch store is a tmpfs install.sh creates itself, so it is never already there. A mount of
  # a real device counts as the root being mounted, which is what terraform.sh's second run sees.
  # util-linux findmnt answers for a mountpoint and never for a directory inside one: a shared drive
  # mounts the root partition at $root, so its store is a directory inside that filesystem, not a
  # mount of its own. The old stub answered any path once a mount had happened, which hid that.
  stub findmnt <<EOF
#!/usr/bin/env bash
echo "findmnt \$*" >> "$calls"
case "\$*" in *scratch*) exit 1 ;; esac
path="\${@:\$#}"
src="\${TMPFS:-/dev/vda2}"
# Each mount is recorded as "<target> <device>", so a mount of the ESP at /mnt/boot never answers
# for /mnt. A line naming only a target is the fake terraform.sh's answer, and gets the default src.
# grep is stubbed in this suite, so the file is read line by line instead.
while read -r target device; do
  if [ "\$target" = "\$path" ]; then echo "\${device:-\$src}"; exit 0; fi
done < "$stubs/mounted_at"
if [ "\$(cat "$stubs/mounted" 2>/dev/null)" = 1 ] && [ "\$path" = /mnt/nix ]; then echo "\$src"; exit 0; fi
exit 1
EOF

  # terraform.sh reads the table and the signatures: a Windows-shaped drive with a Linux partition
  # last. Signatures are per partition, so the suite can make any of them blank.
  stub sfdisk <<EOF
#!/usr/bin/env bash
echo "sfdisk \$*" >> "$calls"
printf '{"partitions":[{"node":"/dev/vda1","type":"C12A7EA9-344C-4175-A575-202976385741"},{"node":"/dev/vda2","type":"0FC63DAF-8483-4772-8E79-3D69D8457574"}]\n'
EOF

  stub blkid <<EOF
#!/usr/bin/env bash
echo "blkid \$*" >> "$calls"
case "\$*" in
  */dev/vda1*) t="\${ESP_TYPE:-vfat}" ;;
  */dev/vda2*) t="\${ROOT_TYPE-ext4}" ;;
  */dev/sda*) t="\${ISO_SIG:-}" ;;
  *) t="" ;;
esac
if [ -n "\$t" ]; then printf '%s\n' "\$t"; exit 0; fi
exit 2
EOF

  # terraform.sh reads the table and the recipe through jq; stubbing it keeps the suite off whatever
  # jq this machine happens to have. The recipe's `owns` is read from the file itself rather than a
  # fixture value, so the suite can never drift from the recipe committed in the tree.
  stub jq <<EOF
#!/usr/bin/env bash
echo "jq \$*" >> "$calls"
file=""
for a in "\$@"; do
  case "\$a" in *.json) file="\$a" ;; esac
done
case "\$*" in
*owns*)
  if [ -n "\$file" ]; then /usr/bin/grep -o '"owns": *[a-z]*' "\$file" | sed 's/.*: *//'; else printf 'false\n'; fi ;;
# A query with no file is terraform.sh reading the partition table, which this suite answers from a
# fixture. A query with a file is asked of real jq: the recipe fixtures are real JSON, and a canned
# answer there would hide a query that does not match the file (ADR-e14303caba55's per-entry UUID
# gate is exactly such a query).
*)
  if [ -n "\$file" ]; then
    /usr/bin/jq "\$@"
  else
    printf '/dev/vda1 C12A7EA9-344C-4175-A575-202976385741\n/dev/vda2 0FC63DAF-8483-4772-8E79-3D69D8457574\n'
  fi ;;
esac
EOF

  # Formatting is the destructive step: it is logged, never performed.
  for tool in mkfs.vfat mkfs.ext4 mkfs.btrfs; do
    stub "$tool" <<EOF
#!/usr/bin/env bash
echo "$tool \$*" >> "$calls"
exit \${MKFS_EXIT:-0}
EOF
  done

  # Only a mount of a real device counts as the root being mounted. The scratch store is a tmpfs
  # mkdir is stubbed too: terraform.sh creates the mount point for the ESP, and a real mkdir of /mnt
  # would write to this machine rather than to the fixture. Paths inside the fixture are created for
  # real, because install.sh then chmods and writes into its own scratch store.
  mkdir_real=$(command -v mkdir)
  stub mkdir <<EOF
#!/usr/bin/env bash
echo "mkdir \$*" >> "$calls"
case "\${@: -1}" in
  "$stubs"/*) exec "$mkdir_real" -p "\${@: -1}" ;;
esac
exit \${MKDIR_EXIT:-0}
EOF

  # install.sh creates itself, and recording that would make every later findmnt answer for /mnt —
  # which is how deploy could pass without terraform ever having run. Each mount is recorded against
  # its own target, so an ESP mounted at /mnt/boot never answers for /mnt.
  stub mount <<EOF
#!/usr/bin/env bash
echo "mount \$*" >> "$calls"
case "\$*" in
  */dev/*) printf '%s %s\n' "\${@: -1}" "\${@: -2}" >> "$stubs/mounted_at" ;;
esac
exit \${MOUNT_EXIT:-0}
EOF

  # systemd-run is not stubbed: the scope wrap must actually run the command it wraps, which is
  # what the stubs below would otherwise swallow.
  for tool in nixos-install nixos-enter reboot mkswap swapon modprobe tee chown; do
    env_name="${tool^^}"
    env_name="${env_name//-/_}"
    stub "$tool" <<EOF
#!/usr/bin/env bash
echo "$tool \$*" >> "$calls"
exit \${${env_name}_EXIT:-0}
EOF
  done

  # The ssh keys go into the installed tree, so `install` is where the suite can read back what
  # deploy wrote without touching /mnt on this machine. terraform.sh uses the same command to create
  # directories (-d), which is a no-op here: there is no /mnt to create in.
  stub install <<EOF
#!/usr/bin/env bash
echo "install \$*" >> "$calls"
for a in "\$@"; do
  [ "\$a" = "-d" ] && exit 0
done
dst=\${@:\$#}
src=""
for a in "\$@"; do
  case "\$a" in
    -*) ;;
    "\$dst") ;;
    *) src="\$a" ;;
  esac
done
mkdir -p "$stubs/root\$(dirname "\$dst")"
cp "\$src" "$stubs/root\$dst"
EOF

  # The keys come from whoever invoked the installer, so the suite pins that home instead of the
  # real one on this machine.
  stub getent <<EOF
#!/usr/bin/env bash
echo "getent \$*" >> "$calls"
printf '%s\n' "$stubs/home"
EOF

  # grep is how the reboot guard reads the installed system's shadow; mapping the file into the
  # stub tree keeps /mnt on this machine out of the suite. Anything outside /mnt (the call log,
  # which findmnt greps) is grepped as it really is.
  stub grep <<EOF
#!/usr/bin/env bash
echo "grep \$*" >> "$calls"
# Flags are kept: install.sh asks for ERE (-E) and dropping them would change the match.
flags=()
pat=""
file=""
for a in "\$@"; do
  case "\$a" in
    -*) flags+=("\$a") ;;
    *) if [ -z "\$pat" ]; then pat="\$a"; else file="\$a"; fi ;;
  esac
done
case "\$file" in
  /mnt*) file="$stubs/root\$file" ;;
 esac
 /usr/bin/grep "\${flags[@]}" "\$pat" "\$file"
EOF

  # nixos-install --no-root-passwd leaves placeholders, which is the state the reboot guard refuses.
  mkdir -p "$stubs/root/mnt/etc"
  printf 'root:!::\njosh:!::\n' >"$stubs/root/mnt/etc/shadow"
  printf 'josh:x:1000:100::/home/josh:/run/current-system/sw/bin/fish\n' >"$stubs/root/mnt/etc/passwd"
}

run_install() {
  # INSTALL_SCRATCH keeps the scratch store inside the stub dir instead of /run on this machine.
  INSTALL_SCRATCH="$stubs/scratch" PATH="$stubs:$PATH" bash "$repo/install.sh" "$@"
}

# A recipe file is the layout declaration for a host, shared or owned. It lives in a temp repo so the
# suite never writes into this working tree, and terraform.sh is faked there: install.sh's contract is
# the argv it passes, and terraform.bats covers what terraform.sh does with it. An empty recipe means
# no recipe file at all, which is what an owned host must be refused for.
recipe_repo() { # <host> <recipe json | ""> -> a repo dir holding hosts/<host>/terraform.json
  local dir="$stubs/repo" host="$1"
  mkdir -p "$dir/hosts/$host" "$dir/lib"
  cp "$repo/install.sh" "$dir/"
  cp "$repo/lib/confirm.sh" "$dir/lib/"
  printf '{}\n' >"$dir/flake.nix"
  if [ -n "$2" ]; then printf '%s\n' "$2" >"$dir/hosts/$host/terraform.json"; fi
  cat >"$dir/terraform.sh" <<EOF
#!/usr/bin/env bash
echo "./terraform.sh \$*" >> "$calls"
# The stage's contract is the mount: a run that is not a dry run and not a failure leaves the root
# mounted from a real device, which is what install.sh checks afterwards.
# --verify is the read-only verdict install.sh asks for before it prompts its one stage question, so
# it gets its own exit knob: 0 says the drive already holds what the recipe declares, 1 says the
# stage has destructive work to do.
case "\$*" in
  *--verify*) exit \${TF_VERIFY_EXIT:-0} ;;
  *--dry-run*) exit \${TF_EXIT:-0} ;;
  *) if [ "\${TF_EXIT:-0}" = 0 ]; then printf '%s\n' "\${@: \$#}" > "$stubs/mounted_at"; fi ;;
esac
exit \${TF_EXIT:-0}
EOF
  chmod +x "$dir/terraform.sh"
  printf '%s\n' "$dir"
}

# The recipe this flake commits for its owned host, with its identities stripped: the state a recipe
# is in before its first stamp or its first record. Stripped from the tree file rather than retyped,
# so the fixture cannot drift from it.
owned_recipe() { jq 'del(.partitions[].uuid)' "$repo/hosts/methyl-nixos/terraform.json"; }

# The same recipe with a filesystem identity on every partition — what terraform.sh --stamp writes
# before a drive exists, what --record folds onto one that does, and what deploy accepts. It is the
# committed file itself now, so the fixture cannot drift from it either.
uuid_recipe() { cat "$repo/hosts/methyl-nixos/terraform.json"; }

run_install_in() { # <repo dir> [install.sh args]
  local dir="$1"
  shift
  # Run from the fixture repo, so the recipe the suite wrote is the file install.sh reads — a
  # relative path here would otherwise resolve against this working tree's own hosts/.
  (cd "$dir" && INSTALL_SCRATCH="$stubs/scratch" PATH="$stubs:$PATH" bash "./install.sh" "$@")
}

# INSTALL_PASSWORDS is the way in when there is no terminal to answer a prompt: the VM tier, and any
# scripted run. The stub nixos-enter emulates `chpasswd` by writing a hash into the fixture's shadow,
# so the test proves the effect and not just the call.
stub_chpasswd() {
  stub nixos-enter <<EOF
#!/usr/bin/env bash
echo "nixos-enter \$*" >> "$calls"
# emulates $(chpasswd): replaces the account's placeholder with a real hash
if [ "\${*: -1}" = chpasswd ]; then
  while IFS=: read -r u pw; do
    sed -i "s|^\$u:.*|\$u:\$6\$hash\$::|" "$stubs/root/mnt/etc/shadow"
  done
  exit 0
fi
exit \${NIXOS_ENTER_EXIT:-0}
EOF
}
