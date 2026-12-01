#!/usr/bin/env bash
# The partition table and the room on the drive: sizes, GPT types, sector maths, the checksum that
# proves nothing existing moved, the gaps no partition occupies, and appending entries into them.
# An entry that already exists is never rewritten, resized or retyped.
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

# A partition with no type declared still needs a GPT type: a vfat partition is an ESP, anything
# else is a Linux filesystem partition. The ESP GUID, not the FAT32 GUID — firmware scans partitions
# by the ESP GUID (UEFI 2.7 §12.3), which is what a real ESP carries (C12A7328… on the VM's
# nvme0n1p1); a FAT32-typed partition is a data volume that firmware walks past.
default_type() {
  case "$1" in
  vfat) printf 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B\n' ;;
  *) printf '0FC63DAF-8483-4772-8E79-3D69D8457574\n' ;;
  esac
}

# Recipe sizes are what --emit prints (exact whole units) or what a human writes: bytes, or K/M/G.
# `rest` is not a number, so it is returned as the word and the caller decides what it means.
size_bytes() {
  local s="$1" n mult
  case "$s" in
  rest) printf 'rest\n' && return ;;
  esac
  case "$s" in
  *K) n="${s%K}" mult=1024 ;;
  *M) n="${s%M}" mult=$((1024 * 1024)) ;;
  *G) n="${s%G}" mult=$((1024 * 1024 * 1024)) ;;
  *) n="$s" mult=1 ;;
  esac
  # The number has to be whole before it is multiplied: `1.5G` reaching arithmetic is a syntax error,
  # not the recipe error this contract promises.
  case "$n" in '' | *[!0-9]*) refuse "recipe size '$s' is not bytes, K, M, G or rest" ;; esac
  printf '%s\n' $((n * mult))
}

# A recipe may give a partition type as a GUID or as the 4-character typecode sfdisk also accepts.
# sfdisk --json reports GUIDs, so both are compared as GUIDs.
type_guid() {
  case "${1^^}" in
  83) printf '0FC63DAF-8483-4772-8E79-3D69D8457574\n' ;;
  EF00) printf 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B\n' ;;
  *) printf '%s\n' "${1^^}" ;;
  esac
}

# sect_of <node> — the partition's length in sectors, read off the table.
sect_of() {
  printf '%s\n' "$table" | jq -r --arg node "$1" '.partitiontable.partitions[] | select(.node == $node) | .size'
}

# holds_size <node> <declared> — whether that partition is at least as large as the entry asks for.
# An entry with no size, or `rest`, asks for nothing specific: what it adopts is whatever it is.
holds_size() {
  local sect
  [ -z "$2" ] && return 0
  local want
  want=$(size_bytes "$2")
  [ "$want" = rest ] && return 0
  sect=$(sect_of "$1")
  [ -n "$sect" ] && [ "$sect" != null ] && [ $((sect * 512)) -ge "$want" ]
}

# gpt_name <node> — the name the GPT gives a partition, read off the table.
gpt_name() {
  printf '%s\n' "$table" | jq -r --arg node "$1" '.partitiontable.partitions[] | select(.node == $node) | .name // ""'
}

# Exact size in the largest whole unit, so a recipe never disagrees with the partition it describes:
# a size rounded down would fail the free-space precheck the moment the recipe is resized.
human_size() {
  local bytes="$1" unit mult
  for unit in G M K; do
    case "$unit" in
    G) mult=$((1024 * 1024 * 1024)) ;;
    M) mult=$((1024 * 1024)) ;;
    K) mult=1024 ;;
    esac
    if [ $((bytes % mult)) -eq 0 ]; then
      printf '%s%s\n' "$((bytes / mult))" "$unit"
      return
    fi
  done
  printf '%d\n' "$bytes"
}

# Only the first megabyte: a mkfs writes at the partition's own offset, and a partition that starts
# at sector 2048 begins exactly there, so widening the window would fail a run that touched nothing.
table_checksum() { dd if="$disk" bs=1M count=1 status=none | md5sum | cut -d' ' -f1; }

# 1MiB is the alignment every partition is laid out to, and the last 1MiB of a drive is the backup
# partition table, so it is never usable space.
align=2048

# free_gaps — the 1MiB-aligned ranges no partition occupies, "<start> <sectors>" per line. The last
# 1MiB of the drive is the backup partition table, so it is never free space.
free_gaps() {
  local total prev start size
  total=$((disk_bytes / 512 - align))
  prev=$align
  while read -r start size; do
    [ -n "$start" ] || continue
    if [ "$prev" -lt "$start" ]; then printf '%s %s\n' "$prev" "$((start - prev))"; fi
    prev=$(((start + size + align - 1) / align * align))
  done <<<"$sorted_parts"
  if [ "$prev" -lt "$total" ]; then printf '%s %s\n' "$prev" "$((total - prev))"; fi
}

# place_creations — every entry nothing on the drive describes, laid into free space in recipe order:
# the first 1MiB-aligned gap large enough, and `rest` whatever is left of the last gap. resize is
# never attempted, so "it does not fit" is the answer rather than a smaller partition. Fills
# creations[] with "<entry index> <name> <start sector> <sectors>"; free-space maths is settled here,
# before a single write (slice R2).
creations=()
gap_start=()
gap_sects=()
place_creations() {
  local n i name label fs size type mnt need sect start placed left last used
  used=()
  for i in "${!gap_sects[@]}"; do used+=("0"); done
  for n in "${!entry_lines[@]}"; do
    if [ -n "${resolved[n]}" ]; then continue; fi
    IFS="$sep" read -r name label fs size type mnt <<<"${entry_lines[n]}"
    [ -n "$size" ] || refuse "$name matches no partition on $disk and declares no size: a partition being created cannot be sizeless"
    need=$(size_bytes "$size")
    last=${#gap_sects[@]}
    if [ "$need" = rest ]; then
      [ "$last" -gt 0 ] || refuse "$name declares rest and there is no free space left on $disk"
      start=$((gap_start[last - 1] + used[last - 1]))
      sect=$((gap_sects[last - 1] - used[last - 1]))
      [ "$sect" -gt 0 ] || refuse "$name declares rest and there is no free space left on $disk"
      used[last - 1]=$((gap_sects[last - 1]))
    else
      sect=$((need / 512))
      placed=0
      for i in "${!gap_sects[@]}"; do
        if [ $((gap_sects[i] - used[i])) -ge "$sect" ]; then
          start=$((gap_start[i] + used[i]))
          used[i]=$((used[i] + sect))
          placed=1
          break
        fi
      done
      if [ "$placed" = 0 ]; then
        left=""
        for i in "${!gap_sects[@]}"; do left="$left $(human_size "$((gap_sects[i] * 512))")"; done
        refuse "$name needs $(human_size "$need") and no free gap holds it (free:${left}) — resize is never attempted"
      fi
    fi
    printf '%s: create %s\n' "$name" "$size"
    creations+=("$n$sep$name$sep$start$sep$sect")
  done
}

# append_creations — write each created entry into the gap it was placed for. Appending an entry is
# the only partition-table change shared mode makes (ADR-c2cd97401185): an entry that already exists
# is never modified, resized, renamed or retyped, and the run proves that by comparing the entries
# that existed before the append with the ones after it.
append_creations() {
  local n idx name start sect fs type guid layout before after
  [ "${#creations[@]}" -gt 0 ] || return 0
  before=$(printf '%s\n' "$table" | jq -c '.partitiontable.partitions')
  for n in "${!creations[@]}"; do
    IFS="$sep" read -r idx name start sect <<<"${creations[n]}"
    IFS="$sep" read -r _name _label fs _size type _mnt <<<"${entry_lines[idx]}"
    guid=$(type_guid "${type:-$(default_type "$fs")}")
    confirm "create a new partition on $disk for $name at sector $start ($(human_size "$((sect * 512))")): free space no partition claims" ||
      exit 2
    layout=$(printf 'start=%d,size=%d,type=%s,name=%s\n' "$start" "$sect" "$guid" "$name")
    # A here-string, not a pipe: in a dry run nothing reads stdin, and a pipe would kill the writer.
    run sfdisk --append "$disk" <<<"$layout"
  done
  table=$(sfdisk --json "$disk" 2>/dev/null) || refuse "sfdisk appended no readable partition table on $disk"
  parts=$(printf '%s\n' "$table" | jq -r '.partitiontable.partitions[] | "\(.node) \(.type)"')
  sorted_parts=$(printf '%s\n' "$table" | jq -r '.partitiontable.partitions | sort_by(.start) | .[] | "\(.start) \(.size)"')
  resolve_entries
  after=$(printf '%s\n' "$table" | jq -c '.partitiontable.partitions')
  [ "$(printf '%s\n' "$after" | jq -c ".[:$(printf '%s\n' "$before" | jq 'length')]")" = "$before" ] ||
    refuse "appending moved an existing partition entry on $disk, which is never allowed"
}
