#!/usr/bin/env bash
# Where each recipe entry lives on a drive: the device its own label or uuid names, a partition
# holding its filesystem under its label, or a blank one whose GPT type or name says it — and which
# drive holds the recipe at all. A partition an earlier entry claimed is never claimed twice.
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

# Which of these partitions the host claims as its root: one already holding the filesystem the host
# declared, or a blank one whose GPT type says a Linux filesystem. Signatures it passed over are
# collected in $seen, because "no partition holds ext4" is a different answer from "it holds ntfs".
# It sets $root_part rather than printing, so $seen and $root_part survive the call.
root_part=""
seen=""
find_root() {
  local parts="$1" fs="$2" node type sig
  while read -r node type; do
    [ -n "$node" ] || continue
    sig=$(signature "$node")
    if [ -n "$sig" ]; then
      if [ "$sig" = "$fs" ]; then
        root_part="$node"
        return 0
      fi
      seen="$seen $sig"
      continue
    fi
    case "${type^^}" in
    0FC63DAF-8483-4772-8E79-3D69D8457574 | EBD0A0A2-B9E5-4433-87C0-68B6B72699C7)
      root_part="$node"
      return 0
      ;;
    esac
  done <<<"$parts"
  return 1
}

# The partition the host's own mount point names, when that name resolves on this machine and is one
# of the partitions on this disk. Choosing by signature alone could pick a filesystem of the same
# type that another install owns.
declared_node() {
  local node
  node=$(realpath -e "$1" 2>/dev/null || true)
  if [ -n "$node" ] && printf '%s\n' "$node" | grep -qxF "$nodes"; then
    printf '%s\n' "$node"
  fi
}

# What a drive offers as a boot partition that the recipe did not accept: FAT under some other
# label, or a blank partition whose GPT type says boot. Naming them turns "nothing here is /boot"
# into "declare the label this ESP actually carries".
esp_offers() {
  local cand type sig msg=""
  while read -r cand type; do
    [ -n "$cand" ] || continue
    sig=$(signature "$cand")
    if [ -n "$sig" ]; then
      [ "$sig" = vfat ] || continue
      msg="$msg $cand (vfat, label $(label_of "$cand"))"
      continue
    fi
    case "${type^^}" in
    C12A7328-F81F-11D2-BA4B-00A0C93EC93B | C12A7EA9-344C-4175-A575-202976385741)
      msg="$msg $cand (blank, GPT type ${type^^})"
      ;;
    esac
  done <<<"$parts"
  [ -n "$msg" ] || msg=" no FAT partition and no partition the GPT type says is boot"
  printf '%s\n' "$msg"
}

# resolve_entries — where each recipe entry lives on the drive today, in the order the recipe allows:
# the device its own label names, a partition holding the entry's filesystem under the entry's label,
# a blank partition whose GPT type or GPT name says the entry. A partition holding the right
# filesystem under somebody else's label is named, never taken, and a partition an earlier entry
# claimed is never claimed twice: two entries wanting one partition is a recipe contradiction.
# Fills resolved[] by entry index.
# Discovery runs the same resolution; it never refuses a candidate, so the run's own loud refusal is
# skipped while discovery is asking (drive_matches sets and clears this).
discovering=0

resolve_entries() {
  local line name label fs size type mnt uuid node cand t sig taken="" i=0
  resolved=()
  taken=" "
  for line in "${entry_lines[@]}"; do
    IFS="$sep" read -r name label fs size type mnt <<<"$line"
    uuid="${uuids[$i]:-}"
    i=$((i + 1))
    node=""
    # A declared UUID is the narrowest name available: it identifies one filesystem, where a label is
    # unique only within one drive. It is answered against this drive's partitions only —
    # /dev/disk/by-uuid is global, and a match on another drive is another host's install.
    if [ -n "$uuid" ]; then
      while read -r cand _t; do
        [ -n "$cand" ] || continue
        case "$taken" in *" $cand "*) continue ;; esac
        [ "$(uuid_of "$cand")" = "$uuid" ] || continue
        [ "$(signature "$cand")" = "$fs" ] || continue
        holds_size "$cand" "$size" ||
          refuse "recipe entry $name: $cand carries uuid $uuid and $(human_size "$(($(sect_of "$cand") * 512))"), which is less than the $size the recipe asks for: resize is never attempted"
        node="$cand"
        break
      done <<<"$parts"
      # A declared UUID names a filesystem that already exists, or a blank partition this run is
      # about to fill with that very UUID. Neither is answered by a refusal here: a filesystem under
      # the recipe's own label carrying a different UUID is refused by verification, and a blank
      # partition is formatted with the UUID the recipe asks for.
    fi
    if [ -z "$uuid" ]; then
      case "$name" in
      "$esp_name") node=$(declared_node "$esp_device") ;;
      "$root_name") node=$(declared_node "$root_device") ;;
      esac
    fi
    while read -r cand t; do
      [ -n "$cand" ] || continue
      if [ -n "$node" ]; then continue; fi
      case "$taken" in *" $cand "*) continue ;; esac
      sig=$(signature "$cand")
      if [ "$sig" = "$fs" ]; then
        if [ -z "$label" ] || [ "$(label_of "$cand")" = "$label" ]; then
          if holds_size "$cand" "$size"; then
            node="$cand"
          elif [ "$discovering" = 0 ]; then
            # A filesystem under the recipe's own label that is smaller than the recipe asks for is
            # somebody's install, and a second partition with the same label would be two devices
            # answering to one name. resize is never attempted, so this is answered here, before any
            # write, rather than by formatting something else.
            refuse "recipe entry $name: $cand holds $fs labelled $label and $(human_size "$(($(sect_of "$cand") * 512))"), which is less than the $size the recipe asks for: resize is never attempted"
          fi
        fi
        continue
      fi
      if [ -z "$sig" ] && holds_size "$cand" "$size" &&
        { [ "${t^^}" = "$(type_guid "${type:-$(default_type "$fs")}")" ] || [ "$(gpt_name "$cand")" = "$name" ]; }; then
        node="$cand"
      fi
    done <<<"$parts"
    if [ -n "$node" ]; then
      case "$taken" in *" $node "*) refuse "$name and an earlier entry both claim $node: one partition is not two partitions" ;; esac
      taken="$taken$node "
    fi
    # The one case where a declared UUID is not yet on the drive and the run is still right: the
    # partition it resolved to is blank, so mkfs is about to give it that UUID.
    if [ -n "$uuid" ] && [ -n "$node" ] && [ "$discovering" = 0 ] && [ -z "$(signature "$node")" ]; then
      printf 'terraform.sh: recipe entry %s declares uuid %s, which nothing here carries yet — this run formats it with that uuid\n' "$name" "$uuid" >&2
    fi
    resolved+=("$node")
  done
}

# drive_matches <path> — whether this drive holds a partition any entry of the recipe resolves to.
# Discovery asks the run's own question instead of a fingerprint of its own, so a drive a recipe
# would append into is found as readily as one it would adopt.
drive_matches() {
  local path="$1" n
  table=$(sfdisk --json "$path" 2>/dev/null) || return 1
  parts=$(printf '%s\n' "$table" | jq -r '(.partitiontable.partitions // [])[] | "\(.node) \(.type)"' 2>/dev/null) || return 1
  nodes=$(printf '%s\n' "$parts" | cut -d ' ' -f1)
  # While discovery is asking, "this drive cannot hold the recipe" is an answer about one drive, not
  # a refusal of the whole run: the drive that gets chosen is the one the run then refuses loudly.
  discovering=1
  resolve_entries
  discovering=0
  for n in "${!resolved[@]}"; do
    if [ -n "${resolved[n]}" ]; then return 0; fi
  done
  return 1
}

# candidate_disks — the drives this script may consider: real disks, not removable media, not zram.
# A lsblk name is a bare kernel name on a real machine and a full path in the disk-fixture tier, and
# both are plain paths to every tool below, so one mapping serves both.
candidate_disks() {
  lsblk -J -b -o NAME,TYPE,RM 2>/dev/null |
    jq -r '.blockdevices[] | select(.type == "disk" and .rm == false and .name != "zram0") | .name'
}

disk_path() {
  if [ -e "$1" ]; then printf '%s\n' "$1"; else printf '/dev/%s\n' "$1"; fi
}

# The drive the recipe lives on, found by the recipe's own fingerprints rather than by a kernel name
# that changes between machines. Removable media and zram are never a drive; a drive whose table
# cannot be read is not ours. Zero or several matches refuse rather than guess.
discover_disk() {
  local candidates="" name cand
  while read -r name; do
    [ -n "$name" ] || continue
    cand=$(disk_path "$name")
    drive_matches "$cand" && candidates="$candidates $cand"
  done < <(candidate_disks)
  case "$candidates" in
  '')
    refuse "no drive matches the recipe: no partition here holds a filesystem the recipe declares and none carries the type one of its entries names"
    ;;
  *)
    [ "$(printf '%s\n' "$candidates" | wc -w)" = 1 ] ||
      refuse "two drives match the recipe ($candidates): name one with \"disk\" in the recipe or --disk"
    printf '%s\n' "${candidates# }"
    ;;
  esac
}
