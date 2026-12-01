#!/usr/bin/env bash
# The human-facing VM runner: boot tests/vm-shell.nix and hand its serial console to whoever ran
# this. It is the interactive half of the VM tier; tests/vm-run.sh stays the gate, and the scripted
# smoke (tests/vm-check.bats) drives this same runner with --script so the harness is exercised
# rather than assumed.
#
#   tests/vm-shell.sh                # your keyboard is the guest's console
#   tests/vm-shell.sh --script FILE  # FILE is typed into the console, then the console closes
#   tests/vm-shell.sh --push HOST --boot  # install it, then boot the drive it was installed onto
#
# End a run by typing `poweroff` in the guest (it shuts the VM down, so qemu exits at once) or with
# Ctrl-]. Either way the run dir is deleted on exit, and "poweroff" stops the guest, never the host:
# this machine is the caller's, not the guest's (TEST_DESIGN.md's VM tier rule). Run it with SELinux permissive,
# like the gate:
#
#   sudo setenforce 0 && tests/vm-shell.sh && sudo setenforce 1
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/vm-lib.bash
source "$repo/tests/vm-lib.bash"

# A pause with no line reads as a hang, so every step the runner takes says what it is doing — through
# vm_say, which puts the same line in the log once the log exists.

script=""
push_host=""
boot_drive=""
while [ $# -gt 0 ]; do
  case "$1" in
  --push)
    push_host=${2:-}
    [ -n "$push_host" ] || {
      printf 'vm-shell.sh: --push needs a host name\n' >&2
      exit 2
    }
    shift 2
    ;;
  --boot)
    boot_drive=1
    shift
    ;;
  --script)
    script=${2:-}
    [ -n "$script" ] && [ -f "$script" ] || {
      printf 'vm-shell.sh: --script needs a readable file\n' >&2
      exit 2
    }
    # The probe runs from the share the guest already has, so the runner types one line. Typing the
    # whole file makes the guest echo every line back: lines land in a login getty that swallows
    # them, and the probe's own source text lands in the log beside its output.
    case "$script" in
    "$repo"/*) ;;
    *)
      printf 'vm-shell.sh: --script must be a file in the repo - the guest reads it from /repo\n' >&2
      exit 2
      ;;
    esac
    shift 2
    ;;
  *)
    printf 'vm-shell.sh: unknown argument %s\n' "$1" >&2
    exit 2
    ;;
  esac
done

if [ -n "$boot_drive" ] && [ -z "$push_host" ]; then
  printf 'vm-shell.sh: --boot needs --push HOST - the drive it boots is the one deploy installed\n' >&2
  exit 2
fi
vm_selinux_check || exit 1
if [ ! -e /dev/kvm ]; then
  printf 'vm-shell.sh: /dev/kvm is absent — this tier needs hardware acceleration.\n' >&2
  exit 1
fi
# RAM before anything is created: a --push run holds a guest scope (vm_guest_cap_mb) plus a host-side
# scope (1200M) at the same time. Refuse up front rather than letting systemd-oomd kill the largest
# holder under user.slice mid-run, which on this host is the local model server, not the guest.
vm_headroom_check "$([ -n "$push_host" ] && printf '%s' "$vm_headroom_push" || printf '%s' "$vm_headroom_guest")" || exit 1

# The pid is in the dir name so `vm-run.sh stop` can tell an orphan from a run that is still alive:
# a scope has no main process (systemd.scope(5)), so killing a guest never removes this dir.
run="$vm_tmp/vm-shell-$$"
log=$(vm_log_path vm-shell)
# A probe finishes in seconds; a push run copies a host closure into the guest's store disk and
# installs it onto the drive, so it is minutes of work; only a person at the keyboard needs the
# longest backstop. The value is the ceiling for a guest that never shuts itself down, not a wait
# anyone sits through.
default_timeout=300
[ -n "$script" ] && default_timeout=120
[ -n "$push_host" ] && default_timeout=900
boot_timeout=${VM_SHELL_TIMEOUT:-$default_timeout}
store_mb=${VM_STORE_IMG_MB:-8192}
mkdir -p "$run/tmp/xchg" "$vm_tmp/logs"
# The closure reaches the guest as an uncompressed export of its store paths on a share, not through
# its ssh daemon. The export is written into the run dir on every run and dies with it: no export
# cached on this host may satisfy the guest, so a run proves the closure travels rather than that a
# leftover still decodes. The cost is paid every run.
push_cache="$run/tmp/push-cache"
[ -n "$push_host" ] && mkdir -p "$push_cache"
# The archive this harness used to keep in $vm_tmp is gone; delete it so no run can find it.
[ -d "$vm_tmp/push-cache" ] && rm -rf "$vm_tmp/push-cache"
# --boot boots from files the probe copies out of the installed drive, since a host cannot read a
# file out of a qcow2 without root.
[ -n "$boot_drive" ] && mkdir -p "$run/tmp/deploy-out"

# The store disk, recreated every run so nothing carries over. truncate allocates nothing on XFS and
# mkfs.ext4 defers the inode tables, so the image costs a few megabytes until the guest writes to it
# (measured here: truncate 0 bytes, mkfs 4.3 MB). Never dd or fallocate — those allocate up front.
# debugfs creates upper and work because a mount unit creates no directories and overlayfs refuses a
# missing upperdir, which would read as a boot failure rather than a harness bug.
store_img="$run/tmp/rw-store.img"
truncate -s "${store_mb}M" "$store_img"
mkfs.ext4 -qF "$store_img"
printf 'mkdir /upper\nmkdir /work\n' | debugfs -w "$store_img" >/dev/null
# A run costs a store image plus a blank drive, and the log lives in $vm_tmp/logs, so dropping the
# run dir on exit loses nothing the report needs.
trap 'vm_kill_all; rm -rf "$run"' EXIT
trap 'vm_abort' INT TERM
(vm_watch_harness "$$" "$run") &

# The repo the guest installs from, without git history: the guest only ever reads the working
# tree. The trailing /. copies the contents — `cp -a dir existing-dir` nests the directory inside
# it, which is how a mounted share ends up with nothing at its top level.
vm_say "share: copying the working tree into $run/tmp/xchg"
cp -a "$repo/." "$run/tmp/xchg"
rm -rf "$run/tmp/xchg/.git"

{
  printf 'run=%s\n' "$run"
  printf 'caps: MemoryMax=%s MemorySwapMax=0 timeout=%ss\n' "${vm_guest_cap_mb}M" "$boot_timeout"
  printf 'kvm=%s\n' "$(ls -l /dev/kvm)"
  printf 'store_img=%s apparent=%sM allocated=%sM\n' "$store_img" "$store_mb" "$(du -m "$store_img" | cut -f1)"
} >"$log"

# The closure is built here, in its own scope, before the guest boots: a flake eval inside a 1GB guest
# is exactly the thing that overflows RAM, which is why install.sh takes INSTALL_SYSTEM at all. It
# reaches the guest as raw store paths off this run's own share, so the guest never reads this
# host's live /nix/store — which matters because it has autologin root and no password.
if [ -n "$push_host" ]; then
  # -L prints each derivation's log as it builds and -v keeps a failure's full log, so a build that
  # stalls is readable while it stalls. Its stderr is not sent to $log: the caller's stream carries
  # it (vm-run.sh tees the whole lane into its own log), and $log keeps only this run's markers.
  vm_say "push: building $push_host's closure on the host"
  build_secs=$SECONDS
  push_system=$(vm_scope "vm-push-$$" 1200M bash -c \
    "cd $repo && nix build -L -v --no-link --print-out-paths .#nixosConfigurations.$push_host.config.system.build.toplevel") || {
    printf 'vm-shell.sh: no closure for host %s — the build failed (its log is on the stream above; run markers in %s)\n' "$push_host" "$log" >&2
    exit 1
  }
  # The phase a push spends most of its wall time in, reported rather than buried in the log.
  vm_say "push_build_secs=$((SECONDS - build_secs))"
  printf '%s\n' "$push_system" >"$run/tmp/xchg/push-system"
  printf 'push=%s\n' "$push_system" >>"$log"
  # Copying is the slow half of the handover, and it is paid every run: the archive is this run's, so
  # nothing a previous run packed can stand in for it. One recursive copy, not a shard: Nix refuses a
  # path whose reference is not yet valid in the destination, so arbitrary groups of paths fail
  # (logs/vm-shell-1794360566.log, push_rc=123).
  #
  # `compression=none` on the store URL is what removes the xz: measured on methyl-test's largest path
  # (linux-firmware, 826MB), 1.98s to pack against 142s, and 2.48s to register into a fresh store against
  # 4.02s. The narinfo carries `Compression: none`, so the probes read `file:/push-cache` unchanged — no
  # flag on the read side. `nix-store --export` was tried instead and is out: it packs in 21s but its
  # importer buffers, so it needs more RAM than this guest's cap (a scope at MemoryMax=1300M was killed
  # at 1299MB importing methyl-test's 6.9 GiB export). .pi/PLAN-vm-pack-speed.md carries the numbers.
  rc=0
  start=$SECONDS
  vm_say "push: copying the closure's store paths into $push_cache - uncompressed nar, re-hashed on both sides, nothing cached between runs"
  nix copy --no-check-sigs --to "file://$push_cache?compression=none" "$push_system" >>"$log" 2>&1 || rc=$?
  printf 'push_cache=new\n' >>"$log"
  printf 'push_rc=%s secs=%s\n' "$rc" "$((SECONDS - start))" >>"$log"
  if [ "$rc" -ne 0 ]; then
    printf 'vm-shell.sh: the closure could not be copied for the guest (%s)\n' "$push_system" >&2
    printf 'log=%s\n' "$log"
    exit 1
  fi
  # The guest installs from the working-tree copy in the share, which already carries the uuids the
  # recipe declares. terraform.sh hands mkfs exactly those (identity_for prefers a declared uuid, and
  # --record is a no-op once every uuid is present), so the drive is formatted with the uuids the
  # closure's own fstab names — no rebuild of the closure is needed to make the drive bootable.
  recipe="hosts/$push_host/terraform.json"
  printf 'push_recipe=%s uuids=%s\n' "$recipe" "$([ -f "$repo/$recipe" ] && echo recorded || echo none)" >>"$log"
fi

# ssh is on in the guest, so this run needs a key and a port. The guest authorises whatever this
# user already has in ~/.ssh/authorized_keys, so a second terminal is `ssh -p <port> vm@127.0.0.1`
# with your normal private key. Root is a special user in NixOS, so its authorized_keys lands
# outside /root and ssh goes to a normal user instead. With no authorized_keys file we fall back to
# a per-run keypair. No password is ever typed or passed in argv.
#
# The keys go into the override module as literals, not through builtins.readFile of a per-run path:
# readFile embeds the run directory, so every run's module is a different derivation and pays a
# fresh eval and build (measured here: 14s where the cached eval answers in 3s). Lines containing a
# quote or a backslash are skipped rather than escaped, since ssh keys are base64 plus a comment.
sshkey=""
keys_src="$HOME/.ssh/authorized_keys"
keys_list=""
if [ -s "$keys_src" ]; then
  # A quote or a backslash would need Nix escaping; ssh keys are base64 plus a comment, so a line
  # carrying one is dropped rather than escaped.
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    keys_list="$keys_list\"$line\" "
  done < <(grep -v '["\\]' "$keys_src")
else
  sshkey="$run/host_key"
  ssh-keygen -t ed25519 -N '' -q -f "$sshkey"
  keys_src="$sshkey.pub"
  keys_list="\"$(cat "$keys_src")\""
  printf 'ssh: no ~/.ssh/authorized_keys, using a per-run keypair\n' >>"$log"
fi
port=""
# Loopback by default: the guest is scratch (autologin root, tmpfs root, blank drive), so publishing
# its ssh port on every interface is a person's choice, not the harness's default.
bind=${VM_SHELL_BIND:-127.0.0.1}
for candidate in 2222 2223 2224 2225 2226 2227; do
  [ -z "$(ss -ltnH "sport = :$candidate" 2>/dev/null)" ] && {
    port=$candidate
    break
  }
done
if [ -z "$port" ]; then
  printf 'vm-shell.sh: no free port to forward ssh on\n' >&2
  exit 1
fi

# Per-run config the checked-in guest does not carry: the authorized keys, the forwarded port, and
# the store disk. The store disk is a drive appended to the module's own list, so the guest's
# read-only store image (its own $TMPDIR/store.img) and the blank target drive keep their names:
# /dev/vda, /dev/vdb, then this at /dev/vdc.
override="$run/override.nix"
{
  printf '{ lib,\n  ...\n}:\n{\n'
  printf '  users.users.vm = {\n    isNormalUser = true;\n    openssh.authorizedKeys.keys = [ %s ];\n  };\n' "$keys_list"
  printf '  virtualisation.forwardPorts = [ { proto = "tcp"; host.address = "%s"; host.port = %s; guest.port = 22; } ];\n' "$bind" "$port"
  # shellcheck disable=SC2016  # the $ is Nix string text the generated boot script expands, not a shell expansion here
  # A plain list merges by concatenation (types.listOf's merge), so this appends after the module's
  # own drives rather than replacing them.
  printf '  virtualisation.qemu.drives = [ { file = "$TMPDIR/rw-store.img"; driveExtraOpts.format = "raw"; } ];\n'
  # The writable store moves onto that disk instead of a tmpfs, so registering a host closure costs
  # disk rather than the guest's RAM.
  printf '  virtualisation.writableStoreUseTmpfs = false;\n'
  printf '  virtualisation.fileSystems."/nix/.rw-store" = { device = "/dev/vdc"; fsType = "ext4"; neededForBoot = true; };\n'
  if [ -n "$push_host" ]; then
    # A host closure has to fit on the drive it is installed onto, and the 4 GB default does not.
    printf '  virtualisation.emptyDiskImages = lib.mkForce [ %s ];\n' "${VM_PUSH_DRIVE_MB:-10240}"
    # The closure comes over the 9p share instead: the guest reads this run's export and imports it
    # itself. The source is an absolute host path because it lives in the run dir, which
    # the guest reaches through this same share.
    printf '  virtualisation.sharedDirectories.push = { source = "%s"; target = "/push-cache"; securityModel = "none"; };\n' "$push_cache"
    # 9p's maximum packet size, passed to every share in this guest (/repo, /push-cache, /deploy-out).
    # The pinned nixpkgs default is 16384 (qemu-vm.nix:447, :1486), which makes the gigabyte of
    # store bytes the guest reads off /push-cache a small-packet transfer. A bigger packet costs
    # guest RAM, so this stays a knob: measure the registration span, raise it only while the deploy
    # guest's peak still sits under the cap the suite tolerates.
    printf '  virtualisation.msize = %s;\n' "${VM_PUSH_MSIZE:-262144}"
    if [ -n "$boot_drive" ]; then
      # The probe copies kernel/initrd out of the installed drive here; /mnt is the install
      # target, so a share under it would be shadowed by the mount.
      # The literal must stay literal: Nix passes it to the VM runner, whose shell expands $TMPDIR
      # against the run directory it boots in (vm_boot sets TMPDIR=$run_dir USE_TMPDIR=1), so the
      # guest's /deploy-out lands in exactly $run/tmp/deploy-out, which is where the host reads it.
      # shellcheck disable=SC2016
      printf '  virtualisation.sharedDirectories.deploy = { source = "$TMPDIR/deploy-out"; target = "/deploy-out"; };
'
    fi
  fi
  printf '}\n'
} >"$override"

vm_say "guest: building tests/vm-shell.nix"
guest_secs=$SECONDS
vm_build ./tests/vm-shell.nix "$run/guest" "$override" >>"$log" 2>&1
printf 'guest_build_secs=%s\n' "$((SECONDS - guest_secs))" >>"$log"

fifo="$run/console.fifo"
mkfifo "$fifo"
# tee, not a plain redirect: the console is the interface, so the person who ran this sees it while
# the host still keeps the transcript.
vm_boot "$run/guest" "$run/tmp" "$log" "$boot_timeout" "$fifo" tee &
boot=$!
# The write end opens only after the boot is launched: qemu opens the fifo for reading in the
# background, and an O_WRONLY open of a fifo blocks until a reader exists.
vm_console_open "$fifo"

# RAM is sampled while the guest is up, from the host's own cgroup (the guest's /proc reports its
# own namespace limit).
vm_free_peak "$boot_timeout" qemu-system "$boot" >>"$log" 2>&1 &
peak=$!

# Wait for the autologin shell before anything is typed: serial-getty prints its prompt before the
# shell behind it exists, so lines typed at the first prompt are eaten by login and the guest then
# sits idle at a prompt — which looks exactly like a hung run.
boot_secs=$SECONDS
vm_wait_for "$log" "root@" 90 || {
  printf 'vm-shell.sh: no autologin prompt in the console\n' >>"$log"
  exit 1
}
printf 'boot_wait_secs=%s\n' "$((SECONDS - boot_secs))" >>"$log"

# The guest's own boot banner is the ready signal on the serial console — sshd's line goes to the
# journal, which never reaches ttyS0, and typing before the banner lands in a login getty that
# swallows it. So: wait for the banner, then prove the forwarded port answers from this host. One
# attempt plus one retry covers sshd finishing after the banner; blind retries are what made a
# healthy guest cost a minute.
ssh_opts="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes"
[ -n "$sshkey" ] && ssh_opts="$ssh_opts -i $sshkey"
ssh_base="ssh -p $port $ssh_opts"
ssh_result=""
if vm_wait_for "$log" "Welcome to NixOS" 60; then
  if $ssh_base -o ConnectTimeout=5 vm@127.0.0.1 'echo SSH_OK' >"$run/ssh.out" 2>&1 ||
    {
      sleep 2
      $ssh_base -o ConnectTimeout=5 vm@127.0.0.1 'echo SSH_OK' >>"$run/ssh.out" 2>&1
    }; then
    ssh_result=ok
  fi
fi
printf 'ssh=%s\n' "${ssh_result:-failed}" | tee -a "$log"
# qemu's user-mode networking is a NAT emulator inside qemu: 10.0.2.15 exists only in the guest, so
# the host has no route to it and ssh there never opens a session. The forwarded port is the way in,
# and it is printed once ssh answers, since a person cannot guess which port this run picked.
# Whether it answers is recorded, not fatal: no stage of the push flow depends on it.
if [ "$ssh_result" = ok ]; then
  # With the port published on every interface, the address worth naming is this host's LAN address.
  reach=$bind
  [ "$bind" = "0.0.0.0" ] &&
    reach=$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1)
  printf 'ssh: %s vm@%s — 10.0.2.15 is qemu internal NAT, unreachable from this host\n' "$ssh_base" "${reach:-this host}" | tee -a "$log"
else
  tail -c 200 "$run/ssh.out" >>"$log"
  printf 'vm-shell.sh: ssh did not answer — a person cannot open a terminal into this guest\n' | tee -a "$log"
fi

if [ -n "$script" ]; then
  printf 'bash /repo/%s\n' "${script#"$repo/"}" >&9
  exec 9>&-
  # A probe that reports a failure exits its shell, so the getty respawns and the console goes idle
  # — that idle is what a failing run looks like from the outside. Ending here, on the guest's own
  # marker, is the difference between a report and a hang. poweroff cannot be typed instead: after
  # fail() exits there is no shell, so it would be read as a username at the login prompt.
  if vm_wait_for "$log" "SHELL DONE\|SHELL FAIL" "$boot_timeout"; then
    if grep -aq 'SHELL FAIL' "$log"; then
      # Shared teardown, so a failing run's log carries peak_guest_mb like every other run:
      # vm_kill_scope alone leaves the sampler running and its line races with the exit below.
      vm_end_boot "vm-boot-$$" "$peak" "$boot"
      printf 'probe failed\n' >>"$log"
      printf 'log=%s\n' "$log"
      exit 1
    fi
  fi
else
  # Forward the terminal until the guest is gone. Foregrounded, cat blocks reading stdin, so it never
  # sees qemu's read end close: a person who powers off sits at a dead console and the run never
  # prints its total. Backgrounded, the script waits for qemu and ends the forward itself — a write
  # into a closed fifo would die with SIGPIPE, which is the same exit but only after a keystroke.
  cat >&9 &
  fwd=$!
  wait "$boot" || true
  kill "$fwd" 2>/dev/null || true
fi
exec 9>&-
vm_end_boot "vm-boot-$$" "$peak" "$boot"

# Boot the drive the probe installed onto. The guest is shut down first: its qcow2 holds the installed
# system, and the second qemu boots the kernel and initrd the probe copied out of it (D7).
if [ -n "$boot_drive" ]; then
  qemu=$(grep -ao '/nix/store/[^ ]*-qemu[^ ]*/bin/qemu-system-x86_64' "$run"/guest/bin/run-*-vm | head -1)
  [ -n "$qemu" ] || {
    printf 'vm-shell.sh: the built VM script names no qemu binary\n' >&2
    exit 1
  }
  out="$run/tmp/deploy-out"
  for f in kernel initrd append.txt; do
    if [ ! -s "$out/$f" ]; then
      printf 'vm-shell.sh: the probe left no %s in %s\n' "$f" "$out" >&2
      exit 1
    fi
  done
  printf 'disk_boot=%s append=%s\n' "$run/tmp/empty0.qcow2" "$(cat "$out/append.txt")" >>"$log"
  # The drive answers for its own mounts. systemd reaches multi-user even when a plain fstab mount
  # fails, so the login prompt below only proves the boot members mounted; the pairs here are every
  # path the recipe declares, boot members and subvolume members alike, and the drive reads them with
  # findmnt from inside itself. They are typed rather than read from a share, because this boot has
  # none. A subvolume member is only live if it is mounted from the subvolume the recipe names, and that
  # shows up in findmnt's SOURCE, which reports a subvolume mount as <device>[/@name] -- the field
  # terraform.sh --emit reads (lib/drive-emit.sh), and --raw for the same reason it uses it. The options
  # are not it: the kernel normalises the name fstab was given to the absolute path (subvol=/@name).
  # The marker is built at runtime by printf "DRIVE %s", so the console's echo of this typed line
  # cannot pass for an answer the drive never gave.
  pairs=$(jq -r '[.partitions[] | select(.mount != null and (.subvolumes // []) == []) | "\(.mount):"] + [.partitions[] | (.subvolumes // [])[] | "\(.mount):\(.name)"] | .[]' "$repo/$recipe") || {
    printf 'vm-shell.sh: the recipe %s is not readable, so the drive has no mounts to check\n' "$recipe" >&2
    exit 1
  }
  pairs=${pairs//$'\n'/ }
  [ -n "$pairs" ] || {
    printf 'vm-shell.sh: the recipe %s declares no mounts, so --boot would prove nothing\n' "$recipe" >&2
    exit 1
  }
  # shellcheck disable=SC2016  # the $ below is text the drive's shell expands, not an expansion here

  drive_probe=$(printf 'miss=""; for e in %s; do p=${e%%:*}; s=${e#*:}; src=$(findmnt -r -n -o SOURCE "$p"); [ -n "$src" ] || { miss="$miss $p"; continue; }; [ "$s" = "" ] || case "$src" in */"$s]") ;; *) miss="$miss $p"; esac; done; printf "DRIVE %%s: every declared mount live%%s\n" "$([ -z "$miss" ] && echo OK || echo FAIL)" "$miss"' "$pairs")
  fifo_disk="$run/console-disk.fifo"
  mkfifo "$fifo_disk"

  # Multi-user is proven by the installed system's own login prompt, not by a systemd line: plymouth
  # swallows "Reached target Multi-User System" on this console, and serial-getty — the prompt — only
  # starts once multi-user is reached. A drive that fails to mount its uuids drops to emergency mode
  # instead, which prints no login prompt, so this marker separates the two. The offset is recorded
  # here because the deploy guest wrote its own prompt into the same log earlier.
  boot_start=$(wc -c <"$log")
  boot_secs=$SECONDS
  vm_boot_disk "$out/kernel" "$out/initrd" "$(cat "$out/append.txt")" "$run/tmp/empty0.qcow2" "$log" \
    "${VM_BOOT_TIMEOUT:-300}" "$qemu" "$fifo_disk" &
  disk=$!
  # The write end opens right after the launch: with no writer qemu reads EOF on its stdin and exits
  # at once. Login is answered on a second writer, opened at the prompt by vm_serial_login.
  vm_console_open "$fifo_disk"

  # Sampled in its own background job, so the pid lands in this shell: assigning $(...) inside a
  # backgrounded pipeline leaves peak_disk empty here, and the wait below waits for nothing.
  vm_free_peak "${VM_BOOT_TIMEOUT:-300}" qemu-system "$disk" | tee -a "$log" &
  peak_disk=$!

  if vm_wait_for "$log" 'login:' "${VM_BOOT_TIMEOUT:-300}" "$boot_start"; then
    printf 'BOOT OK: installed generation reached its login prompt\n' >>"$log"
    printf 'disk_boot_secs=%s\n' "$((SECONDS - boot_secs))" >>"$log"
  else
    printf 'installed drive never reached a login prompt\n' >>"$log"
    vm_kill_scope "vm-disk-boot-$$"
    printf 'log=%s\n' "$log"
    exit 1
  fi
  # The login is answered here, not left idle: postdeploy wrote root's password into the installed
  # tree in the deploy guest, so the drive's own getty can open a shell and the probe above can answer
  # from inside it. The password is typed, never echoed by login, so it stays out of the log.
  drive_pass=$(grep '^root:' "$repo/tests/vm-spike-secrets.env" | cut -d: -f2)
  [ -n "$drive_pass" ] || {
    printf 'vm-shell.sh: the password fixture names no root, so --boot cannot open a shell in the drive\n' >&2
    exit 1
  }
  if ! VM_SERIAL_PROBE="$drive_probe" vm_serial_login "$log" root "$drive_pass" \
    "${VM_BOOT_TIMEOUT:-300}" 'DRIVE PROBE DONE' '' "$boot_start" "$fifo_disk"; then
    printf 'installed drive did not answer its login or report its mounts (step=%s)\n' "$VM_LOGIN_STEP" >>"$log"
    vm_kill_scope "vm-disk-boot-$$"
    printf 'log=%s\n' "$log"
    exit 1
  fi
  exec 9>&-

  vm_end_boot "vm-disk-boot-$$" "$peak_disk" "$disk"
fi

# The tier's whole wall clock, pack to drive boot, in the run's own log. The phase markers give
# spans; only a total says whether the phases are the cost or the gaps between them are.
printf 'total_secs=%s\n' "$SECONDS" >>"$log"
printf 'log=%s\n' "$log"
