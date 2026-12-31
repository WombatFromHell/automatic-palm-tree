#!/usr/bin/env bash
# Run one command inside a transient systemd scope with a memory cap, so a suite that
# balloons is killed here instead of swapping the machine.
#
# systemd.resource-control(5): MemoryHigh= throttles and reclaims, MemoryMax= is the hard cap
# and OOM-kills inside the unit. Swap is capped rather than forbidden: with MemorySwapMax=0 an
# allocation that cannot be met from free RAM stalls instead of being killed. Half the cap keeps
# cannot quietly eat the whole swap device.
# `--scope` runs the command as a child of systemd-run and inherits its stdio, so output needs
# no --pipe (this systemd rejects --pipe with --scope anyway). -q drops the unit notice, and
# --expand-environment=no stops systemd-run blanking the `${...}` interpolations inside a Nix
# expression passed as an argument.
#
# Usage: tests/nix-eval.sh <memory-max-MB> -- <command> [args...]
# TEST_TIMEOUT_SEC defaults to 300 seconds; set it to 0 to disable the wall-clock limit.
# Prints `peak=<MB>` on stderr: the highest the scope ever reached. Set TEST_SCOPE_NAME to name
# the unit (must be a systemd unit name: no '/'). Falls back to an unscoped run, reporting
# `peak=n/a`, when no scope can be started.
set -u
timeout_sec="${TEST_TIMEOUT_SEC:-300}"
case "$timeout_sec" in
'' | *[!0-9]*)
  echo "nix-eval.sh: TEST_TIMEOUT_SEC must be a non-negative integer" >&2
  exit 2
  ;;
esac
if [ "$timeout_sec" -gt 0 ] && ! command -v timeout >/dev/null 2>&1; then
  echo "nix-eval.sh: timeout is required when TEST_TIMEOUT_SEC is nonzero" >&2
  exit 2
fi

cap="${1:?usage: nix-eval.sh <memory-max-MB> -- <command> [args...]}"
shift
[ "${1:-}" = -- ] || {
  echo "nix-eval.sh: expected '--' after the memory cap" >&2
  exit 2
}
shift

# Availability: try to start a scope. The bus socket exists on this box while the manager is
# unreachable, so stat-ing it reports "scopable" and every suite then FAILs on a systemd-run
# error. A failed probe is the fact, so it runs unscoped and prints peak=n/a — the same line
# tests/run.sh already turns into peak=n/a when no peak comes back.
if ! systemd-run --user --scope -q --unit="nix-eval-probe-$$.scope" true >/dev/null 2>&1; then
  if [ "$timeout_sec" -gt 0 ]; then
    timeout "$timeout_sec" "$@"
  else
    "$@"
  fi
  code=$?
  if [ "$code" = 124 ] && [ "$timeout_sec" -gt 0 ]; then
    echo "nix-eval.sh: timed out after ${timeout_sec}s" >&2
  fi
  # The command's own output may end without a newline (`nix eval --raw` does), which would run
  # the peak line into the last output line and corrupt whatever parses it.
  printf '\npeak=n/a\n' >&2
  exit "$code"
fi

# Output is a file rather than a command substitution: a substitution would wait for the
# backgrounded scope before the poll loop could run.
tmp=$(mktemp "${TMPDIR:-/tmp}/nix-eval-out.XXXXXX")
trap 'rm -f "$tmp"' EXIT

# systemd reports MemoryPeak only while the unit exists, and it is the peak *so far*, so it is
# polled while the eval is alive: a fast suite exits before a slow poll would ever sample it.
# MemoryCurrent/MemoryPeak are bytes. The pid is appended because a scope killed by OOM stays
# 'failed' in systemd's unit table, and a second systemd-run with the same --unit then refuses
# with "already loaded" instead of running.
unit="${TEST_SCOPE_NAME:-nix-eval}-$$.scope"
run=(
  systemd-run --user --scope -q --expand-environment=no --unit="$unit"
  -p "MemoryHigh=$((cap * 9 / 10))M"
  -p "MemoryMax=${cap}M"
  -p "MemorySwapMax=$((cap / 2))M"
  "$@"
)
if [ "$timeout_sec" -gt 0 ]; then
  run=(timeout "$timeout_sec" "${run[@]}")
fi
"${run[@]}" >"$tmp" 2>&1 &
runner=$!
# MemoryPeak is anonymous RAM; MemorySwapPeak is what spilled to disk, which is the part that
# stalls the machine rather than killing the unit. Older systemd reports nothing for it, so it
# reads 0. One `systemctl show` asks for all three properties and prints them in the order asked;
# three calls per sample cost ~150 subprocesses per second per job, and with the gate's concurrent
# jobs that is CPU the suites being measured could have used. `sleep 0.1` is coarse on purpose:
# MemoryPeak is a cumulative maximum, so it cannot be missed by sampling less often.
peak=0
swap=0
num() {
  case "${1:-}" in '' | *[!0-9]*) printf '0' ;; *) printf '%s' "$1" ;; esac
}
while kill -0 "$runner" 2>/dev/null; do
  mapfile -t vals < <(systemctl --user show "$unit" \
    -p MemoryCurrent -p MemoryPeak -p MemorySwapPeak --value 2>/dev/null)
  current=$(num "${vals[0]:-}")
  reported=$(num "${vals[1]:-}")
  spilled=$(num "${vals[2]:-}")
  [ "$reported" -gt "$peak" ] && peak=$reported
  [ "$current" -gt "$peak" ] && peak=$current
  [ "$spilled" -gt "$swap" ] && swap=$spilled
  sleep 0.1
done
wait "$runner"
code=$?
if [ "$code" = 124 ] && [ "$timeout_sec" -gt 0 ]; then
  systemctl --user stop "$unit" >/dev/null 2>&1 || true
  echo "nix-eval.sh: timed out after ${timeout_sec}s" >&2
fi
if [ "$code" = 137 ]; then
  echo "nix-eval.sh: killed at ${cap}MB (MemoryMax) — raise TEST_MEMORY_MAX_MB or split the eval" >&2
fi
printf '%s\n' "$(cat "$tmp")"
echo "peak=$((peak / 1024 / 1024))MB swap=$((swap / 1024 / 1024))MB" >&2
exit "$code"
