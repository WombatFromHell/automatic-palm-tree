#!/usr/bin/env bash
# The prompt gate both install.sh (ADR-ca72f792db52) and terraform.sh (ADR-b77ec913151f) share: one
# destructive step, one answer, and no terminal means nobody gave permission. Sourced, so the caller
# owns --dry-run/--force and therefore $dry and $force.
# shellcheck disable=SC2154

say() { printf '%s\n' "$*"; }

# Without a terminal the step is refused rather than assumed. --force / INSTALL_FORCE=1 is the only
# non-interactive override, and --dry-run runs nothing.
confirm() {
  if [ "$dry" = 1 ]; then
    say "[dry-run] $1"
    return 0
  fi
  if [ "$force" = 1 ]; then
    say "$1 (forced)"
    return 0
  fi
  if [ ! -t 0 ]; then
    say "refused: $1 needs a confirmation and there is no terminal (use --force or INSTALL_FORCE=1)"
    return 2
  fi
  printf 'confirm [y/N]: '
  read -r answer
  if [ "$answer" != "y" ]; then
    say "not confirmed: nothing done"
    return 2
  fi
}

run() {
  if [ "$dry" = 1 ]; then
    say "[dry-run] $*"
    return 0
  fi
  "$@"
}

# The first megabyte of a drive only: the partition table lives there, and a partition that
# starts at sector 2048 begins exactly where that window ends, so formatting one is not a
# table change (ADR-b77ec913151f). install.sh and terraform.sh (via lib/drive-table.sh) both
# prove nothing existing moved with this, so there is one copy: <path> is the drive.
table_checksum_of() { dd if="$1" bs=1M count=1 status=none | md5sum | cut -d' ' -f1; }

# The memory caps both scripts put on the build scope: MemoryHigh throttles first, MemoryMax
# kills, MemorySwapMax bounds any spill. Each caller keeps its own exec form (install.sh's
# scoped() vs bootstrap.sh's --unit); only the caps and the probe are shared.
# shellcheck disable=SC2034  # consumed by install.sh and bootstrap.sh, which source this file
mem_caps=(-p MemoryHigh=2600M -p MemoryMax=3072M -p MemorySwapMax=1024M)
memory_scope_probe() { systemd-run --user --scope -q --expand-environment=no true >/dev/null 2>&1; }
