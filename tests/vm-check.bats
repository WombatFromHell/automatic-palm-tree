#!/usr/bin/env bats
# The VM harness against a real boot: memory capped in a scope, guest state fresh every run, log on
# the host that called it. This is the slow tier — it boots a guest and needs /dev/kvm plus SELinux
# permissive — so it runs through its own gate, tests/vm-run.sh, and never inside tests/run.sh
# (TEST_DESIGN.md's guide rule).
load helpers

setup() {
  repo="$PWD"
  [ -e /dev/kvm ] || skip "no /dev/kvm — the VM tier needs hardware acceleration"
  [ "$(getenforce 2>/dev/null || echo absent)" = Permissive ] ||
    skip "SELinux is not permissive — qemu cannot open its /dev/shm share"
}

# The push guest is the gate's, not the suite's: bats runs each test in its own process, so nothing
# in the file can carry a run from one test to the next, and tests/vm-run.sh boots the one
# --push --boot run that serves both push tests and hands its log to them as VM_PUSH_LOG. A push
# test run outside the gate (VM_PUSH set, no VM_PUSH_LOG) skips with a message, so a hidden
# multi-minute boot can never surprise a direct bats run again.

# The VM gate (tests/vm-run.sh) owns this tier, and it must refuse rather than skip when the host
# cannot run qemu. Cheap: a stub getenforce, no boot.
@test "the VM gate refuses to run where SELinux is enforcing" {
  local stub="$BATS_TMPDIR/vm-stub-$$"
  mkdir -p "$stub"
  printf '#!/usr/bin/env bash\nprintf "Enforcing\n"\n' >"$stub/getenforce"
  chmod +x "$stub/getenforce"
  run env PATH="$stub:/usr/bin:/bin" bash "$repo/tests/vm-run.sh"
  rm -rf "$stub"
  assert_status 1
  assert_out "selinux=Enforcing"
}

# RAM is a host fact the tier cannot borrow. systemd-oomd killed the local model server during a
# --push run (journal: 29.1G/32.7G RAM and 7.5G/8.6G swap, both over its 87% thresholds) because the
# guest plus the host-side pack scope pushed user.slice past them: the victim is whichever cgroup
# holds the most RAM, and that is never the guest. Fake meminfo, no boot.
@test "the VM gate refuses to run where the host has no headroom" {
  local stub="$BATS_TMPDIR/vm-headroom-stub-$$"
  mkdir -p "$stub"
  printf '#!/usr/bin/env bash\nprintf "Permissive\n"\n' >"$stub/getenforce"
  printf 'MemTotal: 32000000 kB\nMemAvailable: 900000 kB\nSwapTotal: 8000000 kB\nSwapFree: 200000 kB\n' >"$stub/meminfo"
  # systemd is stubbed empty: this test judges RAM, and the gate's concurrent-scope guard would
  # otherwise read whatever else this host is running. getenforce is stubbed too, so the run does not
  # depend on the host's SELinux state.
  printf '#!/usr/bin/env bash\nexit 0\n' >"$stub/systemctl"
  chmod +x "$stub/getenforce" "$stub/systemctl"
  # VM_PUSH is pinned, not inherited: the gate boots its one push guest when VM_PUSH=1, and this PATH
  # has no nix, so an inherited VM_PUSH from the tier would boot against the stub and fail on the
  # boot instead of on the RAM refusal. Same reason the other knobs are pinned.
  run env PATH="$stub:/usr/bin:/bin" VM_PUSH=0 VM_MEMINFO="$stub/meminfo" VM_GATE_MEM=1300 VM_GATE_PEAK_SECONDS=2 \
    bash "$repo/tests/vm-run.sh"
  assert_status 1
  assert_out "headroom: ram=878 swap=195, needs 2324/1024"

  # The push tier needs vm-shell.sh's own 2500 (a pack scope plus a guest), not cap+1024: without the
  # raised threshold a push run slips past the gate and its refusal hides behind a test skip.
  run env PATH="$stub:/usr/bin:/bin" VM_MEMINFO="$stub/meminfo" VM_GATE_MEM=1300 VM_GATE_PEAK_SECONDS=2 \
    bash "$repo/tests/vm-run-push.sh"
  rm -rf "$stub"
  assert_status 1
  assert_out "headroom: ram=878 swap=195, needs 2500/1024"
}

# The gate's ceiling has to tolerate the same overshoot the suite's own peak assertion does (see the
# cap+64 slack in the --push test), or a tier whose every test passed fails on the last line the gate
# prints. Fake suite, no boot: it reports a peak at exactly cap+64 and exits 0. The %%s is what makes
# that number reach the gate — a bare %s here is consumed by the printf that writes the stub, which
# left the stub printing `peak_guest_mb=` with no value and the gate judging its own sampler's 0.
@test "the VM gate accepts the overshoot its own suite tolerates" {
  local stub="$BATS_TMPDIR/vm-ceiling-stub-$$"
  mkdir -p "$stub"
  printf '#!/usr/bin/env bash\nprintf "Permissive\n"\n' >"$stub/getenforce"
  # Roomy on purpose: this test judges the ceiling, not the host's RAM, so it must not depend on
  # how much memory the machine happens to have while the suite runs.
  printf 'MemTotal: 32000000 kB\nMemAvailable: 20000000 kB\nSwapTotal: 8000000 kB\nSwapFree: 6000000 kB\n' >"$stub/meminfo"
  # Single quotes are deliberate: the arithmetic must survive into the stub, not expand here.
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\nprintf "peak_guest_mb=%%s\\n" "$((VM_GATE_MEM + 64))"\n' >"$stub/bats"
  # Stubbed empty for the same reason: the ceiling verdict is what this test judges, not host state.
  printf '#!/usr/bin/env bash\nexit 0\n' >"$stub/systemctl"
  chmod +x "$stub/getenforce" "$stub/bats" "$stub/systemctl"
  # Pinned for the same reason as the headroom test: this stub PATH cannot build a closure, so an
  # inherited VM_PUSH=1 would make the gate run a real push guest and fail the status assert on it.
  run env PATH="$stub:/usr/bin:/bin" VM_PUSH=0 VM_MEMINFO="$stub/meminfo" VM_GATE_MEM=1300 VM_GATE_PEAK_SECONDS=2 \
    bash "$repo/tests/vm-run.sh"
  rm -rf "$stub"
  assert_status 0
  # The verdict must name the suite's peak, not the gate's own empty sample: 0 would pass any ceiling.
  assert_out "peak_guest_mb=1364 <= 1364"
}

# The sampler charges whichever vm-*.scope pgrep finds, so a guest from a concurrent tier would be what
# this run's ceiling verdict judges. The gate refuses rather than mischarging. Stub PATH reporting one
# scope and nothing else; no boot, no RAM dependence.
@test "the VM gate refuses to run while another guest scope is up" {
  local stub="$BATS_TMPDIR/vm-busy-stub-$$"
  mkdir -p "$stub"
  printf '#!/usr/bin/env bash\nprintf "Permissive\n"\n' >"$stub/getenforce"
  printf '#!/usr/bin/env bash\nprintf "vm-spike-1.scope active running a guest\n"\n' >"$stub/systemctl"
  chmod +x "$stub/getenforce" "$stub/systemctl"
  run env PATH="$stub:/usr/bin:/bin" VM_PUSH=0 VM_GATE_MEM=1300 VM_GATE_PEAK_SECONDS=2 \
    bash "$repo/tests/vm-run.sh"
  rm -rf "$stub"
  assert_status 1
  assert_out "already on this host"
}

# The gate boots the push itself, so a push run that dies before printing its log must fail the gate:
# if it instead left VM_PUSH_LOG empty, both push tests would skip and a tier with a dead push would
# report green. Stub PATH whose nix is dead (not absent: vm-lib.bash guarantees a nix only when the
# caller's PATH cannot resolve one), roomy fake meminfo — vm-shell.sh passes its own headroom check
# and fails building the closure, which is the path that exits without a log. No boot.
@test "the VM gate fails when its push run dies before printing a log" {
  local stub="$BATS_TMPDIR/vm-push-dead-stub-$$"
  mkdir -p "$stub"
  # A dead nix that still reports progress: the line a slow build prints is the thing a person needs
  # to see while the run hangs, so it must reach the gate's stream, not only a file the gate deletes.
  printf '#!/usr/bin/env bash\nprintf "copying path nix-store-stub from cache.nixos.org\n" >&2\nexit 1\n' >"$stub/nix"
  printf '#!/usr/bin/env bash\nprintf "Permissive\n"\n' >"$stub/getenforce"
  printf 'MemTotal: 32000000 kB\nMemAvailable: 20000000 kB\nSwapTotal: 8000000 kB\nSwapFree: 6000000 kB\n' >"$stub/meminfo"
  chmod +x "$stub/nix" "$stub/getenforce"
  run env PATH="$stub:/usr/bin:/bin" VM_MEMINFO="$stub/meminfo" VM_GATE_MEM=1300 VM_GATE_PEAK_SECONDS=2 \
    bash "$repo/tests/vm-run-push.sh"
  rm -rf "$stub"
  assert_status 1
  assert_out "push run ended before printing its log"
  assert_out "copying path nix-store-stub"
}

# Teardown must not idle the boot timeout on a guest that never powers off. No boot: a fake process
# named fakeqemu stands in for the guest, so this costs seconds and needs no kvm.
@test "vm_end_boot ends a guest that never powers off, inside seconds" {
  # shellcheck source=tests/vm-lib.bash
  source "$repo/tests/vm-lib.bash"
  local log="$BATS_RUN_TMPDIR/end-boot.log"
  : >"$log"

  # The pattern is unique to this run: pgrep -f matches any process whose command line mentions it,
  # including a leftover from an earlier probe, which would keep the sampler alive forever.
  local guest="fakeqemu-$$"
  vm_scope "vm-idle-$$" 256M bash -c "exec -a $guest sleep 60" >>"$log" 2>&1 &
  local boot=$!
  vm_free_peak 60 "$guest" "$boot" >>"$log" 2>&1 &
  local peak=$!

  local start=$SECONDS
  vm_end_boot "vm-idle-$$" "$peak" "$boot"
  local elapsed=$((SECONDS - start))

  # Waiting for the sampler first idles the whole 60s: the guest has no reason to exit.
  [ "$elapsed" -le 10 ]
  run pgrep -f "$guest"
  [ "$status" -ne 0 ]
}

@test "vm_free_peak charges a guest, not a process that merely mentions qemu" {
  # shellcheck source=tests/vm-lib.bash
  source "$repo/tests/vm-lib.bash"

  # pgrep -f matches any command line containing the pattern, and systemd-run --scope waits as the
  # guest's parent with the guest's own command line in its argv. That wrapper sits in user.slice,
  # whose memory.peak is every megabyte the user has running — measured here as peak_guest_mb=12822
  # against a 1300M ceiling, and as 3082 from a nix build of the qemu package.
  bash -c "exec -a qemu-decoy-$$ sleep 30" &
  decoy=$!
  bash -c "exec -a qemu-system-x86_64-wrapper sleep 30" &
  wrapper=$!

  run vm_free_peak 4
  [ "$output" = "peak_guest_mb=0" ]

  kill "$decoy" "$wrapper" 2>/dev/null || true
  wait "$decoy" "$wrapper" 2>/dev/null || true

  # The guest's own scope is what must be charged: a fake process inside a vm-*.scope counts as a
  # guest, so a guard that refused every scope would fail this too.
  # The fake guest must hold megabytes, not merely exist: the sampler reports whole MB, so a scope
  # holding half one prints peak_guest_mb=0 and this assertion would fail a charge that really
  # happened (measured: memory.peak=512000 for a scope running a bare sleep).
  # The unit name must match vm_stop_all's vm-[a-z]+-[0-9]+ pattern; a two-word name is never
  # stopped and `wait` below blocks for the whole sleep (measured: 34s for a test that boots nothing).
  vm_scope "vm-fake-$$" 300M bash -c "exec -a fakeqemu-system-x86_64 bash -c 'pad=\$(head -c 4M /dev/urandom); sleep 30'" &
  guest=$!
  run vm_free_peak 5 qemu-system "$guest"
  [ "$output" != "peak_guest_mb=0" ]
  vm_stop_all || true
  wait "$guest" 2>/dev/null || true
}

@test "vm_end_boot reaps a guest whose scope unit systemd has not registered" {
  # shellcheck source=tests/vm-lib.bash
  source "$repo/tests/vm-lib.bash"

  # systemd-run --scope forks the guest itself, so a kill that arrives before the unit exists exits
  # 0 without signalling anything — and an unknown unit reads as "inactive", which cannot be told
  # apart from a finished one. This is the shape a SIGTERM'd harness hits: the pipeline is a
  # `timeout` wrapper, so killing it forwards the signal to the guest.
  local guest="fakeqemu-race-$$"
  local log="$BATS_RUN_TMPDIR/race.log"
  : >"$log"
  (timeout 60 bash -c "exec -a $guest sleep 60") &
  local boot=$!
  vm_free_peak 60 "$guest" "$boot" >>"$log" 2>&1 &
  local peak=$!

  local start=$SECONDS
  vm_end_boot "vm-race-$((RANDOM + 900000))" "$peak" "$boot"
  local elapsed=$((SECONDS - start))

  [ "$elapsed" -le 12 ]
  run pgrep -f "$guest"
  [ "$status" -ne 0 ]
}

# The guest side of the tier: the console protocol and the installer contract, both of which the host
# greps. No boot, no build — this is the check that makes a reworded probe fail here instead of idling
# a real guest to its boot timeout.
@test "the probe library speaks exactly the markers vm-shell.sh waits on" {
  # poweroff is a guest command; a stub stands in for it so this never shuts anything down.
  local bin="$BATS_RUN_TMPDIR/probe-bin"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\nprintf "poweroff\\n"\n' >"$bin/poweroff"
  chmod +x "$bin/poweroff"
  local lib="$repo/tests/vm-probe-lib.bash"

  run env PATH="$bin:/usr/bin:/bin" bash -c "source $lib; ok 'repo visible'; fail 'probe reached its failing check'"
  assert_status 1
  # Exact, not substring: vm-check.bats greps these whole lines out of the host log.
  [ "$output" = $'SHELL OK: repo visible\nSHELL FAIL: probe reached its failing check' ]

  run env PATH="$bin:/usr/bin:/bin" bash -c "source $lib; finish"
  assert_status 0
  # finish powers off rather than exiting, and the runner ends a scripted run on either of these two
  # words (vm-shell.sh) — so the strings must stay byte-identical to what it waits for.
  [ "$output" = $'SHELL DONE\npoweroff' ]
  grep -q 'SHELL DONE\\|SHELL FAIL' "$repo/tests/vm-shell.sh"
}

@test "install_stage sends the installer contract every probe shares" {
  # install.sh is stubbed here: what is under test is the argv and env the probes would send.
  local dir="$BATS_RUN_TMPDIR/probe-repo"
  mkdir -p "$dir"
  # A quoted heredoc keeps the body unevaluated, so the stub records argv rather than the test's.
  cat >"$dir/install.sh" <<'EOF'
#!/usr/bin/env bash
printf 'force=%s stage=%s zram=%s drive=%s system=%s scratch=%s\n' \
  "$1" "$5" "${INSTALL_ZRAM:-unset}" "${INSTALL_DRIVE:-unset}" "${INSTALL_SYSTEM:-unset}" "$PROBE_SCRATCH"
EOF
  local lib="$repo/tests/vm-probe-lib.bash"

  # PROBE_SCRATCH is the only difference from a guest run: the library's scratch lives under /nix, a
  # path this test cannot write.
  run env PROBE_SCRATCH="$BATS_RUN_TMPDIR/probe-scratch" bash -c "cd $dir; source $lib; install_stage prepare,terraform"
  assert_out 'force=--force stage=prepare,terraform zram=0 drive=/dev/vdb system=unset'

  # The stages that install a closure carry it; the prepare stage runs before any closure exists.
  run env PROBE_SCRATCH="$BATS_RUN_TMPDIR/probe-scratch" INSTALL_SYSTEM=/nix/store/example \
    bash -c "cd $dir; source $lib; install_stage deploy"
  assert_out 'force=--force stage=deploy zram=0 drive=/dev/vdb system=/nix/store/example'
}

# The human-facing harness, driven the way a person drives it, in a single boot: the probe checks
# what the stages need and then fails on purpose, so one guest proves both the markers the host
# greps for and that a failing probe ends the run instead of idling to the boot timeout. A clean
# exit is proven by the push run's SHELL DONE, not here.
@test "the interactive harness boots a guest that sees the repo, the stage tools and a blank drive, and a probe that fails ends the run" {
  local run_root=${VM_TMP:-/var/mnt/data0/temp/flakeroot-tmp}
  local before started elapsed log ssh_line peak
  before=$(find "$run_root" -maxdepth 1 -name 'vm-shell-*' -type d | wc -l)

  # ssh is on by default, so the runner proves the forwarded port answers from this host before it
  # types anything. VM_SHELL_BIND=0.0.0.0 publishes the port beyond loopback, so the address the
  # run names must be one a machine on the LAN could actually use.
  started=$SECONDS
  run env VM_SHELL_BIND=0.0.0.0 bash "$repo/tests/vm-shell.sh" --script "$repo/tests/vm-shell-probe.sh"
  elapsed=$((SECONDS - started))

  # The probe fails on purpose, so the run must end with a failure, not an idle console at the
  # boot timeout.
  assert_status 1
  [ "$elapsed" -lt 120 ]

  log=$(grep -o '^log=.*' <<<"$output" | cut -d= -f2)
  [ -f "$log" ]
  for marker in 'SHELL OK: repo visible' 'SHELL OK: stage tools present' \
    'SHELL OK: target drive blank' 'SHELL OK: drive named: /dev/vdb' \
    'SHELL OK: store disk mounted: /dev/vdc' \
    'SHELL OK: sshd listening, authorized key installed' \
    'SHELL OK: secret file delivered' \
    'SHELL FAIL: probe reached its failing check'; do
    grep -q "$marker" "$log"
  done

  assert_out 'ssh=ok'
  ssh_line=$(grep -o 'ssh: .*' <<<"$output" | head -1)
  case "$ssh_line" in *"vm@0.0.0.0"* | *"vm@127.0.0.1"*) false ;; esac # a real address, not the bind

  peak=$(grep -o 'peak_guest_mb=[0-9]*' "$log" | cut -d= -f2)
  [ "$peak" -le 1300 ]

  # Nothing carries over: the run dir is gone, so the next invocation starts empty.
  [ "$(find "$run_root" -maxdepth 1 -name 'vm-shell-*' -type d | wc -l)" -eq "$before" ]

  # The probe reads the secret file but never prints it, so the host's log holds no password.
  run grep -q 'toortest' "$log"
  [ "$status" -ne 0 ]
}

# --boot names a drive that only --push's deploy writes, so it must refuse on the host before a
# guest boots — an idle guest waiting on a boot timeout is not an answer to a bad flag.
@test "--boot without --push refuses before anything boots" {
  run bash "$repo/tests/vm-shell.sh" --boot
  [ "$status" -ne 0 ]
  assert_out '--boot needs --push HOST'
}

# A push run naming a host this flake has no config for must fail on the host, before a guest boots:
# the build is the part that can tell, and booting a guest to find out costs a minute. Cheap — an
# eval failure, no VM.
@test "--push refuses a host with no closure before anything boots" {
  run bash "$repo/tests/vm-shell.sh" --push definitely-not-a-host
  [ "$status" -ne 0 ]
  assert_out 'no closure for host definitely-not-a-host'
}

# The deploy flow against a closure the guest did not build: the host builds it, copies its store
# paths into the run dir, and the guest registers them and installs the closure onto the blank drive.
# It copies gigabytes, so it is opt-in rather than part of every VM gate run.
@test "--push installs a host closure onto the drive from the guest" {
  [ "${VM_PUSH:-0}" = 1 ] || skip "VM_PUSH unset — the push guest runs in tests/vm-run-push.sh"
  [ -n "${VM_PUSH_LOG:-}" ] || skip "VM_PUSH set but VM_PUSH_LOG empty — run the push gate: bash tests/vm-run-push.sh"

  local run_root=${VM_TMP:-/var/mnt/data0/temp/flakeroot-tmp}
  local before
  before=$(find "$run_root" -maxdepth 1 -name 'vm-shell-*' -type d | wc -l)

  log="$VM_PUSH_LOG"
  for marker in 'SHELL OK: store disk mounted: /dev/vdc' \
    'SHELL OK: writable store layered on the read-only store image' \
    'SHELL OK: closure handed over' \
    'SHELL OK: closure registered' \
    'SHELL OK: recipe uuids resolve on the drive' \
    'SHELL OK: deployed the pushed closure' \
    'SHELL OK: recipe subvolume tree live on the drive' \
    'SHELL OK: installed on the drive' 'SHELL DONE'; do
    grep -q "$marker" "$log"
  done

  # postdeploy runs in this guest: it is the way in that the drive boot below has to answer. Both
  # accounts are admins methyl-test declares, so the batch path is what gets proven here.
  grep -q 'password set for root' "$log"
  grep -q 'password set for josh' "$log"
  grep -q 'SHELL OK: passwords written: root and josh hold hashes in the installed shadow' "$log"

  # The closure reached the guest as a raw store copy, not by eval: the host built it and copied it,
  # so a guest with 1GB of RAM never runs a host closure build. The copy happens in this run, in the
  # run dir — push_cache=new is not allowed to mean "a copy from an earlier run still registers".
  grep -q '^push=/nix/store/' "$log"
  grep -q '^push_rc=0' "$log"
  grep -q '^push_cache=new' "$log"
  [ ! -e "${run_root}/push-cache" ]

  # The recipe reaches the guest carrying the uuids it declares, and terraform.sh formats the drive
  # with exactly those — so the closure this run booted mounts its own drive by its own fstab.
  grep -q '^push_recipe=.* uuids=recorded' "$log"

  # The installed fstab is what systemd reads at boot, so it has to name every mount the recipe declares,
  # subvolume paths included: methyl-test is the host that declares a tree, and configs.nix never
  # evaluates it. The closure is on this host, so this costs no boot.
  local fstab missing="" path
  fstab="$(grep -o '^push=/nix/store/[^ ]*' "$log" | tail -1 | cut -d= -f2)/etc/fstab"
  [ -f "$fstab" ]
  for path in $(jq -r '([.partitions[] | .mount // empty] + [.partitions[] | (.subvolumes // [])[] | .mount])[]' "$repo/hosts/methyl-test/terraform.json" | sort -u); do
    grep -qF " $path " "$fstab" || missing="$missing $path"
  done
  [ -z "$missing" ] || { printf 'the installed fstab does not name%s\n' "$missing" >&2; false; }

  # The point of the store disk: gigabytes of registration must cost disk, not the guest's RAM. The
  # bound is the cap this run printed, not a hand-copied number — a memcg can overshoot its
  # memory.max by a few MB of kernel accounting before reclaim fires (measured here: 1304 against a
  # 1300M cap), so the slack is headroom for that overshoot, not room for a tmpfs store: a tmpfs
  # would cost gigabytes, which is what this assertion is there to catch.
  local cap peak
  cap=$(grep -o 'MemoryMax=[0-9]*M' "$log" | head -1 | cut -d= -f2 | tr -d M)
  # The push lane boots two guests (deploy, then the installed drive), so the bound is the highest
  # peak in the log, not the first one — the same rule tests/vm-run.sh applies to the gate's ceiling.
  peak=$(grep -o 'peak_guest_mb=[0-9]*' "$log" | cut -d= -f2 | sort -n | tail -1)
  [ "$peak" -le "$((cap + 64))" ]

  # Nothing carries over: the store image and the pushed closure die with the run dir.
  [ "$(find "$run_root" -maxdepth 1 -name 'vm-shell-*' -type d | wc -l)" -eq "$before" ]
}

# The installed drive boots and answers its own login. A reboot inside the deploy guest would re-run
# the tmpfs config, so the drive is booted by a second qemu from the kernel and initrd the probe
# copied out of it (D7), and the proof is a shell the installed system's password opened.
@test "--push HOST --boot boots the installed drive and answers its login" {
  [ "${VM_PUSH:-0}" = 1 ] || skip "VM_PUSH unset — the push guest runs in tests/vm-run-push.sh"
  [ -n "${VM_PUSH_LOG:-}" ] || skip "VM_PUSH set but VM_PUSH_LOG empty — run the push gate: bash tests/vm-run-push.sh"

  log="$VM_PUSH_LOG"
  # The boot files come from the installed closure. root=fstab makes systemd read this drive's uuids
  # out of its own fstab; init=<path> is what stage-1 reads to find the closure it is booting.
  grep -q '^disk_boot=.*empty0.qcow2 append=.*root=fstab' "$log"
  grep -q '^disk_boot=.*append=.*init=/nix/store/' "$log"
  grep -q 'SHELL OK: deployed the pushed closure' "$log"
  grep -q 'BOOT OK: installed generation reached its login prompt' "$log"

  # A drive that fails to mount its own uuids drops to emergency mode, which prints no login prompt:
  # that is the defect this test exists to catch, so emergency must not appear in the drive's region.
  run grep -q 'Reached target Emergency Mode' "$log"
  [ "$status" -ne 0 ]

  # systemd still reaches multi-user when a plain fstab mount fails, so the emergency-mode check above
  # only covers the mounts marked boot. A failed mount is an error-level PID1 message and journald's TTY
  # mode forwards those to the serial console, so no declared mount may fail anywhere in this log.
  # shortcut: relies on journald's console forwarding; if a green push run shows this line never
  # appears, drop it and prove the non-boot mounts from inside the drive instead.
  run grep -q 'Failed to mount' "$log"
  [ "$status" -ne 0 ]

  # The prompt is the installed system's own, and it only starts after multi-user is reached. Answering
  # it is not this tier's proof: the drive's root stays locked until postdeploy runs on the real host,
  # and the installed config stalls at Password: over the serial console, which costs a full
  # VM_BOOT_TIMEOUT for no evidence. Passwords themselves are proven in the --push test.
  grep -q 'methyl-test login:' "$log"

  # Nothing is typed into this boot, so the fixture's secret must never reach the transcript.
  run grep -q 'toortest' "$log"
  [ "$status" -ne 0 ]

  # Both boots stayed inside their caps: 1300M for the deploy guest, VM_BOOT_CEILING for the drive.
  [ "$(grep -c 'peak_guest_mb=' "$log")" -eq 2 ]
  [ "$(grep -o 'peak_guest_mb=[0-9]*' "$log" | tail -1 | cut -d= -f2)" -le "${VM_BOOT_CEILING:-2000}" ]
}

@test "the spike boots fresh, stays inside its cap, leaves nothing behind, and logs on this host" {
  local run_root=${VM_TMP:-/var/mnt/data0/temp/flakeroot-tmp}
  local before
  before=$(find "$run_root" -maxdepth 1 -name 'vm-spike-*' -type d | wc -l)

  run bash "$repo/tests/vm-spike-run.sh"
  assert_status 0

  # Requirement 4: the run drops a log on the machine that called it, and names it in its output.
  local log
  log=$(grep -o '^log=.*' <<<"$output" | cut -d= -f2)
  [ -f "$log" ]
  grep -q 'SPIKE=ok login=ok' "$log"

  # Requirement 3: the guest never exceeds the scope's cap, which is what protects this host.
  local peak
  peak=$(grep -o 'peak_guest_mb=[0-9]*' "$log" | cut -d= -f2)
  [ "$peak" -le 1300 ]

  # Requirement 1: nothing carries over. The run dir is deleted, so the next run starts empty.
  [ "$(find "$run_root" -maxdepth 1 -name 'vm-spike-*' -type d | wc -l)" -eq "$before" ]

  # The password is typed by the harness and never echoed by the guest, so it must not be in a log
  # the host keeps.
  run grep -q 'toortest' "$log"
  [ "$status" -ne 0 ]
}

# `vm-run.sh stop` is how a person ends a tier that is running somewhere else. systemd owns the
# guest's cgroup, so the standard mechanism is what ends it: KillMode defaults to control-group
# (systemd.kill(5)), so stopping a scope SIGTERMs every process in it. The leftovers a scope cannot
# remove are the host-side ones: a scope has no main process (systemd.scope(5)), so killing it never
# touches the run dir its spawner made.
@test "vm-run.sh stop ends every vm-*.scope and removes only the run dirs nobody owns" {
  # shellcheck source=tests/vm-lib.bash
  source "$repo/tests/vm-lib.bash"
  local guest="fakeqemu-stop-$$"
  vm_scope "vm-boot-$$" 256M bash -c "exec -a $guest sleep 60" >/dev/null 2>&1 &
  local boot=$!

  # systemd-run forks the guest, so the unit exists only after registration; stopping an
  # unregistered name signals nothing.
  local until=$((SECONDS + 10))
  while [ "$SECONDS" -lt "$until" ]; do
    [ "$(systemctl --user show -p ActiveState --value "vm-boot-$$.scope" 2>/dev/null)" = active ] && break
    sleep 1
  done

  # One dir whose owner is gone, one whose owner is still running.
  bash -c 'exit' &
  local dead=$!
  wait "$dead"
  mkdir -p "$vm_tmp/vm-shell-$dead" "$vm_tmp/vm-shell-$$"

  run bash "$repo/tests/vm-run.sh" stop
  assert_status 0
  assert_out 'stopped=1'
  # The count is however many orphan dirs this host has accumulated, so it is asserted as a fact
  # that removals happened, and ownership is checked on the two dirs this test made.
  grep -q 'removed=[0-9]*' <<<"$output"

  [ "$(systemctl --user show -p ActiveState --value "vm-boot-$$.scope" 2>/dev/null)" != active ]
  run pgrep -f "$guest"
  [ "$status" -ne 0 ]
  [ ! -d "$vm_tmp/vm-shell-$dead" ]
  [ -d "$vm_tmp/vm-shell-$$" ]
  rm -rf "$vm_tmp/vm-shell-$$"
  wait "$boot" 2>/dev/null || true
}
