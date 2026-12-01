#!/usr/bin/env bash
# --emit: the recipe a drive describes, printed and written by nobody but the operator. stdout is
# JSON alone, so --emit > hosts/<host>/terraform.json is the workflow; everything a human has to
# change is stderr. No write of any kind. Only a partition whose signature is a filesystem
# format_blank can format is emitted — a blank partition carries no intent (ADR-2e63b3079610).
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

emit_recipe() {
  [ -z "$recipe" ] || refuse "--emit writes a recipe from the drive; --recipe reads one: pick one"
  if [ -z "$disk" ]; then
    found=$(candidate_disks)
    [ -n "$found" ] || refuse "no disk found: name the drive with --disk"
    [ "$(printf '%s\n' "$found" | wc -w)" = 1 ] ||
      refuse "several disks found ($(printf '%s\n' "$found" | tr '\n' ' ')): name one with --disk"
    disk=$(disk_path "$found")
  fi
  command -v sfdisk >/dev/null || refuse "sfdisk is required to read the partition table"
  table=$(sfdisk --json "$disk" 2>/dev/null) || refuse "no partition table on $disk: nothing to emit"
  rows=$(printf '%s\n' "$table" | jq -r '(.partitiontable.partitions // []) | to_entries[] | "\(.key+1)\u001f\(.value.node)\u001f\(.value.size)\u001f\(.value.name // "")"' 2>/dev/null) ||
    refuse "cannot read the partition table on $disk"
  [ -n "$rows" ] || refuse "no partitions on $disk: nothing to emit"

  # The largest non-vfat filesystem is the root candidate; its name is remembered so its mount is
  # set when the JSON is written, rather than patched into the rows afterwards.
  kept=()
  best_name=""
  best_bytes=0
  # The root candidate's node and filesystem, kept so the subvolume tree below can be read off the
  # device rather than guessed.
  best_node=""
  best_fs=""
  skipped=""
  while IFS="$sep" read -r idx node size pname; do
    [ -n "$node" ] || continue
    fs=$(signature "$node")
    # A left-out partition is named the way a human would recognise it: the GPT partition name, with
    # the index as the fallback when the table has no name to read.
    known="${pname:-partition $idx}"
    if [ -z "$fs" ]; then
      skipped="$skipped $known (no filesystem)"
      continue
    fi
    case "$fs" in
    ext4 | vfat | btrfs) ;;
    *)
      skipped="$skipped $known ($fs)"
      continue
      ;;
    esac
    label=$(blkid -o value -s LABEL "$node" 2>/dev/null || true)
    name=$(printf '%s' "$label" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_-' '-')
    # An unlabeled partition still needs a handle in the recipe: a vfat partition is an ESP whatever
    # it came with, and name is only the handle the plan and subvolumes print, not a device name.
    if [ -z "$name" ]; then
      if [ "$fs" = vfat ]; then name="esp"; else name="p$idx"; fi
    fi
    mount=""
    bytes=$((size * 512))
    if [ "$fs" = vfat ]; then
      mount="/boot"
    elif [ "$bytes" -gt "$best_bytes" ]; then
      best_name="$name"
      best_bytes="$bytes"
      best_node="$node"
      best_fs="$fs"
    fi
    kept+=("$name$sep$label$sep$fs$sep$(human_size "$bytes")$sep$mount$sep$(mount_opts "$fs")$sep$(uuid_of "$node")")
  done <<<"$rows"

  if [ "${#kept[@]}" = 0 ]; then
    refuse "nothing on $disk has a filesystem terraform.sh can reproduce (${skipped# }): a recipe that identifies nothing is not a recipe"
  fi
  # $root is empty when nothing was a root candidate, and a row never has an empty name, so the
  # guess only ever lands on the largest filesystem.
  # The subvolume tree is content of the root filesystem, so it is emitted only from what is mounted
  # on it: findmnt reports a subvolume mount as <device>[/@name], and --raw keeps a wrapped device
  # name from splitting into rows that invent mounts (finding 12). Nothing mounted emits nothing -- a
  # tree guessed here would name subvolumes the drive does not have (ADR-2e63b3079610). `boot` is not
  # inferable from a mount, so it is never emitted.
  subs=""
  if [ "$best_fs" = btrfs ]; then
    dev=$(realpath "$best_node" 2>/dev/null || printf '%s' "$best_node")
    subs=$(findmnt -r -t btrfs -o TARGET,SOURCE 2>/dev/null |
      jq -R -s --arg dev "$dev" '
          split("\n") | map(select(length > 0)) |
          map(capture("^(?<mount>[^ ]+) +(?<source>.+)$")) |
          map(select(.source | startswith($dev + "["))) |
          map({name: (.source | capture("\\[(?<n>.+)\\]$") | .n | ltrimstr("/")), mount: .mount})' 2>/dev/null) ||
      subs=""
    [ "$subs" = "[]" ] && subs=""
  fi

  jq -n --arg rows "$(printf '%s\n' "${kept[@]}")" --arg sep "$sep" --arg root "$best_name" --arg subs "$subs" '{
      owns: false,
      partitions: ($rows / "\n" | map(select(. != "")) | map(
        . as $r | ($r / $sep) |
        {name: .[0], label: .[1], fs: .[2], size: .[3], mount: (if .[0] == $root and .[4] == "" then "/" else .[4] end), options: .[5], uuid: .[6]}
        + (if .[0] == $root and $subs != "" then {subvolumes: ($subs | fromjson)} else {} end)
        | with_entries(select(.value != ""))))
    }'

  printf 'terraform.sh --emit: read %s — %d partition(s) terraform.sh can reproduce\n' "$disk" "${#kept[@]}" >&2
  if [ -n "$skipped" ]; then
    printf 'terraform.sh --emit: left out%s — a partition left out is blank or holds a filesystem terraform.sh does not format, so declare the one you want\n' "$skipped" >&2
  fi
  if [ -z "$best_name" ]; then
    printf 'terraform.sh --emit: no partition mounts / yet — declare the Linux partition you intend to create\n' >&2
  fi
  printf 'terraform.sh --emit: mounts are guesses (largest filesystem as /, vfat as /boot); sizes and filesystems came off the drive\n' >&2
  printf 'terraform.sh --emit: options are the ones hosts/<host>/nixos.nix mounts that filesystem with\n' >&2
  if [ "$best_fs" = btrfs ]; then
    if [ -n "$subs" ]; then
      printf 'terraform.sh --emit: subvolumes are the ones mounted on %s; boot: true is not inferable from a mount, declare it on the member that must mount before switch_root\n' "$dev" >&2
    else
      printf 'terraform.sh --emit: no subvolume tree is mounted on %s, so none is emitted -- declare subvolumes only if the host mounts from one\n' "$dev" >&2
    fi
  fi
  printf 'terraform.sh --emit: next: terraform.sh --recipe <file> --mount <dir> --verify\n' >&2
  exit 0
}
