#!/usr/bin/env bash
# Re-reading the drive against the recipe (--verify, read-only), and folding the filesystem
# identities the drive now answers to back into the recipe file (--record).
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

# verify_recipe — re-read the drive against the recipe, read-only. An entry is satisfied when a
# partition holds its filesystem and its label and is at least as large as the recipe asked for; a
# rest entry has to reach the end of usable space, because resizing is never attempted. owns=true
# additionally requires the table to be exactly the recipe's entries, so an extra partition is a
# drive that does not match the recipe.
verify_recipe() {
  [ -n "$recipe" ] || refuse "--verify reads a recipe: --recipe is required"
  local i=0 name label fs size type mnt uuid node sig got want sect end declared count held
  declared=$(printf '%s\n' "$entries" | grep -c '.' || true)
  count=$(printf '%s\n' "$parts" | grep -c '.' || true)
  # Partitions past the recipe are somebody else's layout, whether we are planning or verifying.
  # Fewer than the recipe is only a mismatch once the table has been written: a fresh drive holds
  # none, which is the case owns=true exists to build.
  if [ "$owns" = true ] && [ "$count" -gt "$declared" ]; then
    refuse "the table on $disk holds $count partitions and the recipe declares $declared: owns=true reproduces exactly the recipe, so the extra ones are somebody else's"
  fi
  if [ "$owns" = true ] && [ "$dry" = 0 ] && [ "$count" -lt "$declared" ]; then
    refuse "the table on $disk holds $count partitions and the recipe declares $declared: the layout is not on this drive yet"
  fi
  while IFS="$sep" read -r name label fs size type mnt; do
    [ -n "$name" ] || continue
    uuid="${uuids[$i]:-}"
    if [ "$owns" = true ]; then
      node=$(printf '%s\n' "$table" | jq -r ".partitiontable.partitions[$i].node")
    else
      node=""
      held=""
      while read -r candidate _type; do
        [ -n "$candidate" ] || continue
        [ "$(signature "$candidate")" = "$fs" ] || continue
        if [ -n "$uuid" ] && [ "$(uuid_of "$candidate")" != "$uuid" ]; then continue; fi
        if [ -z "$label" ] || [ "$(label_of "$candidate")" = "$label" ]; then
          node="$candidate"
          break
        fi
        held="$held $(label_of "$candidate")"
      done <<<"$parts"
      # A partition holding the right filesystem under the wrong label is somebody else's install,
      # and it is named rather than reported as missing.
      [ -n "$node" ] || [ -z "$held" ] ||
        refuse "recipe entry $name: $disk has $fs labelled${held}, which is not the label the recipe declares"
    fi
    [ -n "$node" ] && [ "$node" != null ] ||
      refuse "recipe entry $name: no partition on $disk holds $fs${label:+ labelled $label}${uuid:+ carrying uuid $uuid}"

    sig=$(signature "$node")
    [ "$sig" = "$fs" ] || refuse "recipe entry $name: $node holds ${sig:-nothing}, not $fs"
    got=$(label_of "$node")
    if [ -n "$label" ] && [ "$got" != "$label" ]; then
      refuse "recipe entry $name: $node is labelled ${got:-nothing}, the recipe says $label"
    fi
    # A recipe folded in from a recorded file describes these filesystems. Reformatting gives the
    # partition a different UUID, so the recipe then names a filesystem the drive does not hold.
    got=$(uuid_of "$node")
    if [ -n "$uuid" ] && [ "$got" != "$uuid" ]; then
      refuse "recipe entry $name: $node carries uuid ${got:-nothing}, the recipe says $uuid"
    fi

    end=$(printf '%s\n' "$table" | jq -r --arg node "$node" '.partitiontable.partitions[] | select(.node == $node) | .start + .size')
    # An entry with no size asks for nothing: the partition it adopts is whatever it is. The size the
    # partition has is read off the table, not from lsblk, which knows nothing about a partition of a
    # file-backed fixture.
    if [ -n "$size" ]; then
      want=$(size_bytes "$size")
      if [ "$want" = rest ]; then
        [ "$end" -ge $((disk_bytes / 512 - align)) ] ||
          refuse "recipe entry $name: $node stops at sector $end and the usable drive ends at $((disk_bytes / 512 - align))"
      else
        sect=$(printf '%s\n' "$table" | jq -r --arg node "$node" '.partitiontable.partitions[] | select(.node == $node) | .size')
        [ $((sect * 512)) -ge "$want" ] ||
          refuse "recipe entry $name: $node holds $((sect * 512)) bytes and the recipe asks for $size"
      fi
    fi
    if [ "$owns" = true ] && [ -n "$type" ]; then
      local held
      held=$(printf '%s\n' "$table" | jq -r ".partitiontable.partitions[$i].type")
      [ "${held^^}" = "$(type_guid "$type")" ] ||
        refuse "recipe entry $name: $node is type $held, the recipe says $type"
    fi
    i=$((i + 1))
  done <<<"$entries"
}

# record_recipe — the filesystem identities the drive now answers to, folded into the recipe file
# itself. An adopted filesystem keeps the uuid it already carries; a filesystem this run formatted
# carries the identity it was formatted with, which is the derived one when the recipe declared none.
# The recipe lands in the repo, where it is committed: it names one filesystem, where a label is
# unique only within one drive, and the flake mounts exactly what this file says.
#
# install.sh's terraform stage calls it as `--record`. Nothing is written when the recipe already
# declares every identity, so a checked-in recipe re-runs clean.
record_recipe() {
  local n node now out=() missing=0 uuid_json name _label fs _size _type _mnt id
  for n in "${!entry_lines[@]}"; do
    [ -n "${uuids[$n]:-}" ] || missing=1
  done
  [ "$missing" = 1 ] || return 0
  # Re-read the drive rather than reuse a table from earlier in the run, so a partition this run
  # appended is included in whichever mode ran.
  now=$(sfdisk --json "$disk" 2>/dev/null) || refuse "cannot re-read the partition table on $disk to record its identities"
  parts=$(printf '%s\n' "$now" | jq -r '(.partitiontable.partitions // [])[] | "\(.node) \(.type)"')
  resolve_entries
  for n in "${!entry_lines[@]}"; do
    node="${resolved[$n]:-}"
    IFS="$sep" read -r name _label fs _size _type _mnt <<<"${entry_lines[$n]}"
    local id sig
    id=$(uuid_of "$node")
    # What the drive carries wins: reformatting a filesystem to a derived identity would break the
    # config that already names it. A filesystem whose identity blkid cannot read is not blank: a
    # run without root would write a derived identity onto a filesystem that carries another.
    if [ -z "$id" ]; then
      sig=$(signature "$node")
      [ -z "$sig" ] ||
        refuse "recipe entry $name: $node holds $sig but blkid reports no identity — --record needs root to read it"
      id=$(identity_for "$name" "$fs")
    fi
    out+=("$id")
  done
  uuid_json=$(printf '%s\n' "${out[@]}" | jq -R -s -c 'split("\n")[:-1]')
  fold_uuids "$uuid_json"
  printf 'terraform.sh: recorded the filesystem identities into %s — commit that file, and the flake mounts exactly what it names\n' "$recipe" >&2
}
