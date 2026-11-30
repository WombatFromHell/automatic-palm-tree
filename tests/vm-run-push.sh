#!/usr/bin/env bash
# The push entry of the VM gate. tests/vm-run.sh is the gate itself and stays the boot tier; this is
# the entry that also boots the one --push --boot guest, which copies gigabytes and needs vm-shell.sh's
# own 2500MB headroom threshold (a host pack scope plus a guest) instead of the tier's cap+1024.
#
# It only sets VM_PUSH and hands the same gate: the gate keeps owning the single push run, samples it
# into its own log so the ceiling verdict covers the deploy guest, and exports VM_PUSH_LOG for the two
# push tests to assert against. Splitting the push block out into its own script would move the push
# sampler and the interrupt handling with it, and the gate's verdict would then see only the guests
# bats boots.
#
#   sudo setenforce 0
#   bash tests/vm-run-push.sh
#   sudo setenforce 1
set -euo pipefail

exec env VM_PUSH=1 bash "$(cd "$(dirname "$0")" && pwd)/vm-run.sh" "$@"
