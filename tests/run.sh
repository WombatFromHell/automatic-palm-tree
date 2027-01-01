#!/usr/bin/env bash
# Eval-only test gate. Green suites must print "OK <suite>"; the value-tier assertions run as
# nix-unit test attributes (tests/suite.nix), where a must-throw check is an `expectedError`
# attribute rather than a separate file. Nothing here builds a real package: the exceptions are
# tests/appdir.nix, which builds a synthetic AppDir fixture and downloads nothing,
# tests/shellwrap.nix, which builds the two writeShellApplication wrappers so nixpkgs' shellcheck
# runs on the text that ships, tests/pinned-release.nix builds
# modules/packages/pinned-release.nix over a stub asset this file writes, and
# tests/pinned-deb.nix builds modules/packages/pinned-deb.nix over a stub .deb (a dpkg-deb
# build of a compiled stub tree this file writes).
#
# The drive tier -- tests/terraform.bats on real filesystems and the VM fixture host -- is NOT run by
# default: `tests/run.sh --drive` runs it, and config.yml declares it as drivegate so it only runs
# when the drive's own files change.
#
# Every eval goes through tests/nix-eval.sh, which caps it in a transient systemd scope
# (override with TEST_MEMORY_MAX_MB) so a suite that balloons is killed here instead of
# swapping the machine.
set -u
cd "$(dirname "$0")/.." || exit
drive=0
heavy=0
for arg in "$@"; do
  case "$arg" in
  --drive) drive=1 ;;
  --heavy) heavy=1 ;;
  *)
    echo "usage: tests/run.sh [--drive] [--heavy]" >&2
    exit 2
    ;;
  esac
done

# Determinate enables flakes in /etc/nix/nix.conf; upstream Nix has no global config, so the gate
# carries the experimental features itself rather than relying on whatever the host installed.
export NIX_CONFIG="experimental-features = nix-command flakes"

# Each eval is capped at this much memory (tests/nix-eval.sh). One host's config costs ~1.4GB of
# anonymous memory, hence the per-host configs run below. tests/suite.nix is the largest single
# eval (~2.4GB measured), so the floor is set from it rather than from the per-host cost.
mem="${TEST_MEMORY_MAX_MB:-3072}"

# nix writes fetcher locks under $XDG_CACHE_HOME, which is read-only in some
# sandboxes; fall back to a scratch cache dir rather than failing every suite.
cache="${XDG_CACHE_HOME:-$HOME/.cache}"
if ! mkdir -p "$cache" 2>/dev/null || [ ! -w "$cache" ]; then
  cache="${TMPDIR:-/tmp}/nix-eval-cache"
  mkdir -p "$cache"
fi
export XDG_CACHE_HOME="$cache"

fail=0

# missing <label> <reason> — a tier whose tool is absent is a skip locally, but in CI it is lost
# coverage: the gate that runs in CI must fail rather than print ok for suites that never ran.
missing() {
  if [ -n "${CI:-}" ]; then
    echo "FAIL $1 [$2]"
    fail=1
  else
    echo "skip $1 [$2]"
  fi
}

# Assertion floors (tests/floors.sh against tests/suite-ledger.txt): a suite that stops proving
# something is a source change, so this guard only greps -- ~0MB, no eval. Its counts are reused on
# the bats verdict lines below, so an "ok" always says how much was proven.
if floors=$(tests/floors.sh 2>&1); then
  echo "ok   assertion floors [$(awk '{a[$2]+=$3} END{printf "%d assertions, %d checks, %d attrs", a["assert"], a["checks"], a["attrs"]}' <<<"$floors")]"
else
  echo "FAIL assertion floors"
  printf '%s\n' "$floors" | grep '^FAIL' | tail -20
  fail=1
fi

# Every shipped shell helper is linted here, globbed rather than listed: a helper nobody added to a
# list must still be checked (ADR-f21cdaed28ee). writeShellApplication's checkPhase lints the wrapped
# pair too, so those two are checked twice and nothing can escape either way.
# shortcut: inline text passed to writeShellScriptBin (features/hm-gpg/home.nix's pinentry-fallback)
# is not covered here -- upgrading means routing that text through a wrapper the gate builds.
shopt -s nullglob
lint_files=(features/*/*.sh lib/*.sh bootstrap.sh install.sh terraform.sh)
wave=$(mktemp -d "${TMPDIR:-/tmp}/gate-wave.XXXXXX")

# The lint shares nothing with the eval wave, so it runs inside the wave window instead of taking a
# serial stretch of the script at the top or bottom. A job prints its own verdict line; `collect`
# below prints it in the order the caller listed it.
lint=run
command -v shellcheck >/dev/null 2>&1 || lint=skip
# An empty list would leave shellcheck reading stdin, so an unpopulated tree skips rather than hangs.
[ "${#lint_files[@]}" -gt 0 ] || lint=skip
if [ "$lint" = run ]; then
  (
    lint0=$SECONDS
    { shellcheck -f gcc "${lint_files[@]}" 2>&1 && echo "ok   shipped shell lint  ${#lint_files[@]} files  secs=$((SECONDS - lint0))s"; } >"$wave/lint" 2>&1
    printf '%s' "$?" >"$wave/lint.rc"
  ) &
fi

# collect <label> <out-file> — a background check that prints its own verdict line, so it needs no
# scope telemetry to interpret. Only the failure details are shown.
collect() {
  local label="$1" out="$2"
  if [ "$(cat "$out.rc")" = 0 ]; then
    cat "$out"
  else
    echo "FAIL $label"
    tail -20 "$out"
    fail=1
  fi
}
# stamp <file> / secs <file> — per-tier wall time. The gate runs tiers concurrently, so a tier's
# own clock is the only way to see which one is slow; verdict lines carry it in the gate's output.
stamp() { printf '%s' "$SECONDS" >"$1"; }
secs() {
  local t e
  t=$(cat "$1" 2>/dev/null || true)
  [ -n "$t" ] || t=0
  e=$(cat "$1.end" 2>/dev/null || true)
  printf 'secs=%ss' "$((${e:-SECONDS} - t))"
}

# bats_verdict <label> <tap-file> <assert-floor> [peak] — a bats TAP file becomes one verdict line
# carrying the count the ledger floors, and the failures that explain a red tier. Both tiers need
# exactly that, so they share it.
bats_verdict() {
  local label="$1" file="$2" asserts="$3" extra="${4:-}"
  if [ "$(cat "$file.rc")" = 0 ]; then
    echo "ok   $label [$(grep -c '^ok' "$file") passed, $asserts assertions]${extra:+  $extra}"
  else
    echo "FAIL $label [$(grep -c '^not ok' "$file") failed]${extra:+  $extra}"
    grep -E '^not ok|^# ' "$file" | tail -20
    fail=1
  fi
}

# tests/nix-eval.sh reports the scope's highest memory on stderr. Keep the suite's own output on
# one line and carry the peak alongside it, so the cap is auditable: a suite that balloons shows
# up here instead of only in a separate measurement.
peak=""
body=""
shown=""
split_peak() {
  body=$(printf '%s\n' "$1" | grep -v '^peak=')
  # A suite's verdict is its "OK …" line (with its check count) or nix-unit's own tally; nix's
  # warnings and fetch waits land in the same output, so the verdict line shows the verdict rather
  # than whichever line came first.
  shown=$(printf '%s\n' "$body" | grep -E '^"OK|^🎉' | head -n 1)
  [ -n "$shown" ] || shown=$(printf '%s\n' "$body" | head -n 1)
  peak=$(printf '%s\n' "$1" | grep '^peak=' | tail -n 1)
  [ -n "$peak" ] || peak="peak=n/a"
}

# gate_job <out-file> <scope> <cmd...> — a gate in the background, verdict written to <out-file>
# and its exit status to <out-file>.rc, so several independent suites can run at once and still
# print one line each, in the order the caller listed them.
gate_job() {
  local out="$1" scope="$2"
  shift 2
  (
    TEST_SCOPE_NAME="$scope" tests/nix-eval.sh "$mem" -- "$@" >"$out" 2>&1
    printf '%s' "$?" >"$out.rc"
    stamp "$out.t.end"
  ) &
}

verdict() {
  local label="$1" out="$2"
  split_peak "$(cat "$out")"
  if [ "$(cat "$out.rc")" = 0 ]; then
    echo "ok   $label  $shown  $peak  $(secs "$out.t")"
  else
    echo "FAIL $label  $peak"
    printf '%s\n' "$body" | tail -20
    fail=1
  fi
}

# gate <label> <scope> <cmd...> — the synchronous shape of the same gate: run it as gate_job, wait
# for it, and print through verdict, so the verdict line has one printing rule rather than two.
# Nothing else is backgrounded at either call site, so the bare wait cannot race another tier.
gate() {
  local label="$1" scope="$2"
  shift 2
  serial_n=$((serial_n + 1))
  local out="$serial/$serial_n"
  stamp "$out.t"
  gate_job "$out" "$scope" "$@"
  wait
  verdict "$label" "$out"
}

# throttle <max> — hold until fewer than `max` background jobs are running. Each job is capped at
# `mem` by its own scope, but the sum of concurrent jobs is not, so this is what keeps the
# concurrent peak inside what the machine has free.
throttle() {
  while [ "$(jobs -r | wc -l)" -ge "$1" ]; do wait -n; done
}

# `nix develop` is where `tack update <pin>` runs, so the tools it needs must resolve from the
# devShell, not from whatever the host installed. terraform.sh
# is the same claim for the disk tools: the installer ISO is not this devShell, so the gate is where
# "the script only uses tools we ship" gets checked.
#
# One devShell call resolves every tool the gate needs and writes the paths to a file. It used to be
# five devShell evaluations -- this gate, a `nix-unit` probe, the nix-unit run, a `parallel` lookup,
# and the terraform tier -- and the probe and the lookup only re-resolved paths this call already
# produced. nix-unit is printed but not required: absent locally is a skip, absent in CI is a FAIL.

# gate_job prints its verdict from files, so the two synchronous gate calls need a scratch dir for
# their output, statuses and stamps.
serial=$(mktemp -d "${TMPDIR:-/tmp}/gate-serial.XXXXXX")
serial_n=0
devtools=$(mktemp "${TMPDIR:-/tmp}/gate-tools.XXXXXX")
# The single quotes below are deliberate: `$t` must reach the inner bash unexpanded.
# shellcheck disable=SC2016
gate "nix develop resolves tack, disk and parallel tools" devshell nix develop --command \
  env DEVTOOLS_OUT="$devtools" bash -c 'rc=0
    for t in tack curl jq nix bats parallel shellcheck shfmt sfdisk blkid mkfs.vfat mkfs.ext4 mcopy nix-unit; do
      p=$(command -v "$t" 2>/dev/null || true)
      printf "%s=%s\n" "$t" "$p" >>"$DEVTOOLS_OUT"
      if [ -z "$p" ] && [ "$t" != nix-unit ]; then rc=1; fi
    done
    exit "$rc"'
devtools_text=$(cat "$devtools")
rm -f "$devtools"
devpath() { printf '%s\n' "$devtools_text" | grep "^$1=" | cut -d= -f2-; }

# The value-tier assertions run as nix-unit test attributes in one process (tests/suite.nix), so a
# failing attribute prints its own diff and the rest keep running instead of the whole suite
# throwing at the first failure. nix-unit comes from the devShell, so this is skipped when absent,
# exactly like the bats tier. --impure because tests/support.nix reads the flake itself.
if [ "$heavy" = 1 ]; then
  if [ -n "$(devpath nix-unit)" ]; then
    gate "tests/suite.nix" nix-unit nix develop --command nix-unit --impure tests/suite.nix
  else
    missing "tests/suite.nix" "nix-unit not in the devShell"
  fi
else
  echo "skip tests/suite.nix [heavy tier: tests/run.sh --heavy]"
fi
rm -rf "$serial"

# These tiers share nothing but the Nix store, so they run concurrently rather than back to back:
# 23s sequential -> 8s, with at most 4 in flight. Each job is still wrapped in its own memory
# scope, so a ballooning suite is killed by the cap instead of swapping the machine, and a failing
# suite still prints its own diff while the others keep running (nix's exit status is the verdict).
#
# home/mounts/wrap force a host config and outputs forces the flake outputs. The eight builds check
# what a derivation puts in its $out, which is not an evaluated value: appdir re-runs
# hm-ghostty's real installPhase against a synthetic AppDir (src is a placeholder, so no AppImage is
# ever fetched); dsh-appdir re-runs hm-dsh's real installPhase over a synthetic AppDir (src is
# a placeholder, so the 431 MB asset is never fetched); brave-layout re-runs hm-brave's real
# unpackPhase and installPhase over a
# synthetic .deb built by dpkg-deb, where a copy of a store ELF stands in for the patched binary
# (patchelf needs real ELF bytes); brave-pin mocks the fixed pins and runs verify.sh;
# shellwrap is the shipped writeShellApplication text, which writeShellApplication shellchecks;
# pinned-release builds modules/packages/pinned-release.nix over a stub asset it writes itself;
# iets-classic builds features/hm-iets/_classic.nix over a stub nix and asserts the PATH layout.
# graphics-smoke runs the real Vulkan loader against the mesa the table pins, so the pins are proven to steer driver discovery (and to replace it, not join it) rather than merely to name paths that exist; lavapipe stands in for a GPU, so no hardware is required.
# configs.nix evaluates one host per process (see its header): forcing the hosts into one eval
# needs ~4GB, which is over the cap, so they are separate jobs here. support.nix is a fixture library
# and asserts nothing, so it is not run. methyl-test joins as its own job: it ships no Home Manager
# generation, so its checks read a config none of the other hosts' checks can share.
#
# Default wave: small fixture builds. Heavy wave: host/output evals and real-loader graphics-smoke.
# --heavy launches heavy jobs serially through the same scoped runner; default prints skip for them.
# Per-job caps are not a global cap, so heavy mode deliberately uses one job at a time.
# Entries use "scope|label|cmd"; no entry contains a '|'.
light_jobs=(
  "appdir|tests/appdir.nix [fixture build]|nix build --no-link -f tests/appdir.nix"
  "dsh-appdir|tests/dsh-appdir.nix [fixture build]|nix build --no-link -f tests/dsh-appdir.nix"
  "pinned-release|tests/pinned-release.nix [fixture build]|nix build --no-link -f tests/pinned-release.nix"
  "pinned-deb|tests/pinned-deb.nix [deb fixture build]|nix build --no-link -f tests/pinned-deb.nix"
  "iets-classic|tests/iets-classic.nix [fixture build]|nix build --no-link -f tests/iets-classic.nix"
  "brave-layout|tests/brave-layout.nix [deb fixture build]|nix build --no-link -f tests/brave-layout.nix"
  "brave-pin|tests/brave-pin.nix [mock fixed pins + verify.sh]|nix build --no-link -f tests/brave-pin.nix"
  "shellwrap|tests/shellwrap.nix [wrapper build + shellcheck]|nix build --no-link -f tests/shellwrap.nix"
  "inference-router|tests/inference-router.nix [parser contract]|nix build --no-link -f tests/inference-router.nix"
  "inference-runtime|tests/inference-runtime.nix [runtime wrapper smoke]|nix build --no-link -f tests/inference-runtime.nix"
  "llamaswap-runtime|tests/llamaswap-runtime.nix [handoff/unload stub runtime]|nix build --no-link -f tests/llamaswap-runtime.nix"
)
heavy_jobs=(
  "home|tests/home.nix|nix eval --impure --file tests/home.nix"
  "mounts|tests/mounts.nix|nix eval --impure --file tests/mounts.nix"
  "outputs|tests/outputs.nix|nix eval --impure --file tests/outputs.nix"
  "ccache|tests/ccache.nix|nix eval --impure --file tests/ccache.nix"
  "therock|tests/therock.nix|nix eval --impure --file tests/therock.nix"
  "runtime-libs|tests/runtime-libs.nix|nix eval --impure --file tests/runtime-libs.nix"
  "prebuilt-elf|tests/prebuilt-elf.nix|nix eval --impure --file tests/prebuilt-elf.nix"
  "wrap|tests/wrap.nix|nix eval --impure --file tests/wrap.nix"
  "graphics|tests/graphics.nix|nix eval --impure --file tests/graphics.nix"
  "graphics-smoke|tests/graphics-smoke.nix [real Vulkan loader]|nix build --no-link -f tests/graphics-smoke.nix"
  "configs-methyl|tests/configs.nix [methyl]|env TEST_HOST=methyl nix eval --impure --file tests/configs.nix"
  "configs-methyl-nixos|tests/configs.nix [methyl-nixos]|env TEST_HOST=methyl-nixos nix eval --impure --file tests/configs.nix"
  "configs-propyl|tests/configs.nix [propyl]|env TEST_HOST=propyl nix eval --impure --file tests/configs.nix"
  "configs-methyl-test|tests/configs.nix [methyl-test]|env TEST_HOST=methyl-test nix eval --impure --file tests/configs.nix"
)
if [ "$heavy" = 1 ]; then
  wave_jobs=("${heavy_jobs[@]}")
else
  wave_jobs=("${light_jobs[@]}")
fi

if [ "$drive" = 1 ]; then
  # The VM fixture host, asserted against the subvolume tree terraform.sh creates. Eval only: the VM
  # tier that boots it is tests/vm-check.bats, which this gate never runs.
  wave_jobs+=("vm-fixture|tests/vm-fixture.nix|nix eval --impure --file tests/vm-fixture.nix")
fi
# gate_job for one entry: scope up to the first '|', label the next field, cmd the remainder.
launch() {
  local entry="$1" i="$2" scope label
  scope="${entry%%|*}"
  label="${entry#*|}"
  label="${label%%|*}"
  stamp "$wave/$i.t"
  gate_job "$wave/$i" "$scope" bash -c "${entry#*|*|}"
}

if [ "$heavy" = 1 ]; then
  for i in "${!wave_jobs[@]}"; do
    launch "${wave_jobs[i]}" "$i"
    wait
  done
else
  (
    for i in "${!wave_jobs[@]}"; do
      case "${wave_jobs[i]}" in *'|nix build '*) launch "${wave_jobs[i]}" "$i" ;; esac
    done
    wait
  ) &
  for i in "${!wave_jobs[@]}"; do
    case "${wave_jobs[i]}" in *'|nix build '*) continue ;; esac
    throttle 3
    launch "${wave_jobs[i]}" "$i"
  done
  wait
fi
collect "shipped shell lint" "$wave/lint"
for i in "${!wave_jobs[@]}"; do
  label="${wave_jobs[i]#*|}"
  verdict "${label%%|*}" "$wave/$i"
done
if [ "$heavy" = 1 ]; then
  for entry in "${light_jobs[@]}"; do
    label=${entry%%|*}
    label=${label%%|*}
    echo "skip $label [light tier: default tests/run.sh]"
  done
else
  for entry in "${heavy_jobs[@]}"; do
    label=${entry%%|*}
    label=${label%%|*}
    echo "skip $label [heavy tier: tests/run.sh --heavy]"
  done
fi
if [ "$drive" = 0 ]; then
  echo "skip tests/vm-fixture.nix [drive tier: tests/run.sh --drive]"
fi
rm -rf "$wave"

# bootstrap.sh's rebuild is mocked, never run: stubs on PATH stand in for `sudo` and
# `nixos-rebuild`, so nothing here takes root, activates, or builds. The stub reports its own
# cgroup, which proves the memory scope is really wrapping the rebuild rather than being grepped
# for. XDG_RUNTIME_DIR pointing at a bus-less directory takes the unscoped fallback branch.
mock=$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-mock.XXXXXX")
cat >"$mock/sudo" <<'STUB'
#!/usr/bin/env bash
exec "$@"
STUB
cat >"$mock/nixos-rebuild" <<'STUB'
#!/usr/bin/env bash
echo "stub: nixos-rebuild $*"
# The cgroup is the observation that the scope wrap really happened, not a grep for it.
printf 'cgroup=%s\n' "$(cat /proc/self/cgroup)"
STUB
mkdir "$mock/no-bus"
chmod +x "$mock/sudo" "$mock/nixos-rebuild"
scoped=$(PATH="$mock:$PATH" TEST_SCOPE_NAME=bootstrap-scoped tests/nix-eval.sh 600 -- bash bootstrap.sh methyl 2>&1)
unscoped=$(PATH="$mock:$PATH" TEST_SCOPE_NAME=bootstrap-fallback tests/nix-eval.sh 600 -- env XDG_RUNTIME_DIR="$mock/no-bus" bash bootstrap.sh methyl 2>&1)
rm -rf "$mock"

# Two vm-lib.bash guards, both cheap and both host-independent: the memory sampler has to report a
# peak even when nothing matches its pattern yet (pgrep exits 1 before qemu exists, and pipefail made
# that a failed assignment, which under \`set -e\` killed the sampler and left the run log with no
# peak_guest_mb line at all), and vm_headroom_check must refuse to guess the number it needs -- a
# default there is a third RAM constant that can disagree with what the runners actually scope.
# No VM, no eval; the VM tier itself (tests/vm-check.bats) is not in this gate.
vm_lib=$(bash -euo pipefail -c '
  p=zzz-not-running-$RANDOM
  source ./tests/vm-lib.bash
  vm_headroom_check || rc=$?
  vm_free_peak 2 "$p"
  printf "unnamed_rc=%s\n" "${rc:-0}"
' 2>&1)
if ! grep -q '^peak_guest_mb=0$' <<<"$vm_lib" || ! grep -q '^unnamed_rc=1$' <<<"$vm_lib" ||
  ! grep -q 'must name' <<<"$vm_lib"; then
  echo "FAIL vm-lib guards [sampler must report 0 with nothing running; headroom must refuse an unnamed number]"
  echo "$vm_lib"
  fail=1
else
  echo "ok   vm-lib guards [no-peak sampler, unnamed headroom refused]"
fi
# The rebuild's own argv (--install-bootloader, the cache options) is asserted in
# tests/bootstrap.bats; what only the gate can see is the scope: the stub reports its cgroup, which
# names the scope unit when the wrap happened and does not when there is no user bus.
if printf '%s' "$scoped" | grep -q 'stub: nixos-rebuild boot' &&
  printf '%s' "$scoped" | grep -q 'cgroup=.*flakeroot-rebuild' &&
  printf '%s' "$unscoped" | grep -q 'stub: nixos-rebuild boot' &&
  ! printf '%s' "$unscoped" | grep -q 'flakeroot-rebuild'; then
  echo "ok   bootstrap.sh [mocked rebuild: scope wrap + no-bus fallback]"
else
  echo "FAIL bootstrap.sh must rebuild in a memory scope and fall back when there is no user bus"
  echo "$scoped" | tail -8
  echo "$unscoped" | tail -8
  fail=1
fi

# bootstrap.sh and build-harness.sh behaviour is bash-level — which installer flags bootstrap
# picks, which switch command it picks, the trusted-user gate; and which command each nix client
# maps to, what the telemetry line reports, what the harness refuses — so both are bats suites
# against PATH stubs, not eval suites: ~0MB and ~1s. njust's scope x mode argv, its local/remote
# activation split and its xilo push rules are the same kind of thing, so tests/njust.bats joins
# them. credsctl's record contract (one secret per file, extension picks the backend, records are
# immutable) is argv and exit codes too, so tests/creds.bats joins them; its real-tier tests
# run the actual systemd-creds and age and skip when either is absent. credsctl's own sops plumbing
# (recipients from the rules file, the key by command, field edits re-encrypted to the record's own
# recipients) is the same kind of thing, so tests/creds-sops.bats joins them and its real tier runs
# actual sops.
# xilo-wrapped is the same shape: which record it names, what `--` does to that boundary, and that the
# CLI's own argv and exit status survive, so tests/xilo.bats joins them.
# install.sh is staged destruction: which step asks for a yes, what a scripted run refuses, and that
# prepare leaves the partition table byte-identical, so tests/install.bats joins them on stubs.
# cache-check is the eval-only cache pre-flight: its exit codes (0 clean, 1 naming a cache, 2 bad
# host/argument) and the fact that a host name reaches the Nix expression only after it matched the
# flake's own configurations are argv-level, so tests/cache-check.bats joins them on a stubbed `nix`.
# The cache logic itself is eval-tier: tests/caches.nix on the module, tests/configs.nix on real hosts.
# terraform.sh is the shared-drive half, so tests/terraform.bats runs it against real filesystems in
# files: a blank partition gets really formatted, and a partition another OS owns must come back
# byte-identical. No root, no loop device, no derivation (ADR-b77ec913151f).
# The two bats tiers touch nothing in common — every suite and every fixture gets its own temp dir —
# so they overlap instead of running back to back: 8s + 22s -> ~22s, concurrent peak ~850MB. Each
# keeps its own scope, and the verdicts are still printed one per line, stub tier first.
# Guide rule: the default gate is lightweight stub/lint checks and small fixture builds. Heavy
# host/output evals, tests/suite.nix, and graphics-smoke run only with --heavy, serially. The VM
# tier needs /dev/kvm, SELinux permissive and a systemd memory scope, and runs separately with
# bats tests/vm-check.bats. A vm-*.bats suite added to stub_suites is rejected.
# tests/mdrender.bats is the other suite this gate never runs: it drives a live server, so it needs
# the app's own node and cmark-gfm and costs a build. Run it with `bats tests/mdrender.bats`.
stub_suites=(tests/bootstrap.bats tests/build-harness.bats tests/njust.bats tests/creds.bats
  tests/creds-sops.bats tests/xilo.bats tests/install.bats tests/install-deploy.bats tests/install-postdeploy.bats tests/install-terraform.bats tests/install-prepare.bats tests/cache-check.bats
  tests/floors.bats tests/ci.bats tests/nix-eval.bats tests/brave-verify.bats
  tests/brave-drift.bats
  tests/dsh-verify.bats)
for suite in "${stub_suites[@]}"; do
  case "$suite" in
  *vm-*.bats)
    echo "FAIL $suite [the VM tier runs separately, not in this gate]"
    fail=1
    ;;
  esac
done

# F10: floors count a ledgered file's content, not whether this gate runs it. Bats suites must be in
# stub_suites or out_of_gate_suites; eval suites must be imported by tests/suite.nix, listed in
# wave_jobs, or registered in out_of_gate_eval_suites for the heavy tier.
out_of_gate_suites=(tests/terraform.bats tests/vm-check.bats tests/mdrender.bats)
out_of_gate_eval_suites=(
  tests/vm-fixture.nix
  tests/home.nix
  tests/mounts.nix
  tests/outputs.nix
  tests/ccache.nix
  tests/therock.nix
  tests/runtime-libs.nix
  tests/prebuilt-elf.nix
  tests/wrap.nix
  tests/graphics.nix
  tests/configs.nix
)
if [ -r tests/suite-ledger.txt ]; then
  while read -r ledgered_suite kind _; do
    listed=0
    case "$ledgered_suite" in
    "" | \#*) continue ;;
    *.bats)
      for known in "${stub_suites[@]}" "${out_of_gate_suites[@]}"; do
        [ "$known" = "$ledgered_suite" ] && listed=1 && break
      done
      ;;
    *.nix)
      case "$kind" in
      attrs | checks) ;;
      *) continue ;;
      esac
      [ "$ledgered_suite" = tests/suite.nix ] && continue
      if [ ! -r tests/suite.nix ]; then
        echo "FAIL tests/suite.nix [missing nix-unit entry point]"
        fail=1
        continue
      fi
      for known in "${out_of_gate_eval_suites[@]}"; do
        [ "$known" = "$ledgered_suite" ] && listed=1 && break
      done
      if [ "$listed" -eq 0 ] && grep -Fq "(import ./${ledgered_suite##*/})" tests/suite.nix; then
        listed=1
      fi
      if [ "$listed" -eq 0 ]; then
        for job in "${wave_jobs[@]}"; do
          job_label=${job#*|}
          job_label=${job_label%%|*}
          case "$job_label" in
          "tests/${ledgered_suite##*/}" | "tests/${ledgered_suite##*/} "*)
            listed=1
            break
            ;;
          esac
        done
      fi
      ;;
    *) continue ;;
    esac
    if [ "$listed" -eq 0 ]; then
      echo "FAIL $ledgered_suite [ledgered but the gate never runs it]"
      fail=1
    fi
  done <tests/suite-ledger.txt
fi

tiers=$(mktemp -d "${TMPDIR:-/tmp}/bats-tiers.XXXXXX")
if ! command -v bats >/dev/null 2>&1; then
  missing "bats suites" "bats not installed"
  missing "tests/terraform.bats" "bats not installed"
else
  (
    # One bats call with the files in parallel (--no-parallelize-within-files): each suite still runs
    # its tests sequentially inside its own worker, so shared stub state inside a suite survives.
    # `parallel` is borrowed from the devShell onto PATH rather than swapping shells, because
    # creds.bats and creds-sops.bats run the host's real sops/age/systemd-creds. Without it the tier
    # runs sequentially. Measured 35s -> 8s over 331 tests; a failure still names its file.
    jobs=()
    parallel_path=$(devpath parallel)
    if [ -n "$parallel_path" ]; then
      PATH="$(dirname "$parallel_path"):$PATH"
      jobs=(--jobs 8 --no-parallelize-within-files)
    fi
    stamp "$tiers/stub.t"
    bats "${jobs[@]}" "${stub_suites[@]}" >"$tiers/stub" 2>&1
    printf '%s' "$?" >"$tiers/stub.rc"
    stamp "$tiers/stub.t.end"
  ) &
  # The drive tier runs only with --drive: terraform.bats exercises terraform.sh against real
  # filesystems in files (real mkfs, blkid, mtools and sfdisk on sparse files, ADR-b77ec913151f), so
  # it needs the devShell and costs ~12s plus ~1.6GB -- the widest thing the gate can do. config.yml
  # declares it as drivegate, selected when the drive's own files change. 16 jobs: the fixture copies
  # are sparse, so the peak is ~1.39GB with no swap; dense copies at 16 jobs put ~637MB of tmpfs into
  # swap. Measured 46s -> 17s, 80/80 green.
  byte=off
  if [ "$drive" = 1 ]; then
    if command -v nix >/dev/null 2>&1; then
      byte=run
      (
        stamp "$tiers/byte.t"
        TEST_SCOPE_NAME=terraform tests/nix-eval.sh "$mem" -- nix develop --command \
          bash -c 'bats --jobs 16 tests/terraform.bats' >"$tiers/byte" 2>&1
        printf '%s' "$?" >"$tiers/byte.rc"
        stamp "$tiers/byte.t.end"
      ) &
    else
      byte=skip
    fi
  fi
  wait
  stub_asserts=$(printf '%s\n' "$floors" | awk '$2 == "assert" && $1 != "tests/terraform.bats" {s+=$3} END{print s+0}')
  bats_verdict "stub bats suites" "$tiers/stub" "$stub_asserts" "$(secs "$tiers/stub.t")"
  if [ "$byte" = off ]; then
    echo "skip tests/terraform.bats [drive tier: tests/run.sh --drive]"
  elif [ "$byte" = skip ]; then
    missing "tests/terraform.bats" "nix not installed"
  else
    # The scope's peak line is not part of the TAP output, so split it off before reporting.
    split_peak "$(cat "$tiers/byte")"
    byte_asserts=$(printf '%s\n' "$floors" | awk '$2 == "assert" && $1 == "tests/terraform.bats" {s+=$3} END{print s+0}')
    bats_verdict "tests/terraform.bats" "$tiers/byte" "$byte_asserts" "$peak  $(secs "$tiers/byte.t")"
  fi
  rm -rf "$tiers"
fi

# The shipped-shell lint runs as a job in the wave above, so its verdict line prints inside the
# wave window.

echo "gate wall secs=${SECONDS}s"

exit "$fail"
