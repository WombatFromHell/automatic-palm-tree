#!/usr/bin/env bash
# The identities a filesystem answers to: what blkid reads off a device, what a recipe derives
# from <host>/<partition name>, and the one place both are folded into a recipe file. Sourced by
# terraform.sh, which owns the recipe and the drive being read.
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

# A partition with a signature is somebody else's filesystem or somebody else's data; a partition
# without one is space we may fill. blkid exits non-zero when it finds nothing, which is the answer.
signature() { blkid -o value -s TYPE "$1" 2>/dev/null || true; }

# The label a filesystem carries, which is what a recipe entry is checked against.
label_of() { blkid -o value -s LABEL "$1" 2>/dev/null || true; }

# The filesystem UUID, which is what a recipe may declare and what a run records. Unique across every
# drive, where a label is unique only within one.
uuid_of() { blkid -o value -s UUID "$1" 2>/dev/null || true; }

# The identity a run formats a partition with, derived from the recipe rather than invented by mkfs.
# Hashing "<host>/<partition name>" is reproducible, so the same recipe records the same identities
# twice and a checked-in recipe reproduces the same drive. sha256sum is what makes two hosts with the
# same partition names disagree, which is the point: a label is unique only within one drive.
uuid_of_recipe() { # <host> <partition name>
  local h variant
  h=$(printf '%s' "$1/$2" | sha256sum | cut -c1-32)
  # A canonical v4 UUID: version nibble 4, variant nibble one of 8/9/a/b — both taken from the hash
  # so the value stays reproducible instead of random.
  variant=$(printf '%x' $(((0x"${h:16:1}" & 3) | 8)))
  printf '%s-%s-4%s-%s%s-%s' "${h:0:8}" "${h:8:4}" "${h:13:3}" "$variant" "${h:17:3}" "${h:20:12}"
}

# mkfs.fat takes a 32-bit volume id, and blkid reports it as the partition's UUID in the form
# XXXX-XXXX. Upper case because that is what the by-uuid symlink a vfat volume id produces is called.
serial_of_recipe() { # <host> <partition name>
  local h
  h=$(printf '%s' "$1/$2" | sha256sum | cut -c1-8 | tr 'a-f' 'A-F')
  printf '%s-%s' "${h:0:4}" "${h:4:4}"
}

# identity_for <partition name> <fs> <declared> — the identity this run gives the filesystem: what
# the recipe declares when it declares one, and the derived identity otherwise. A run that formats
# without a declared uuid still ends up with an identity the recipe can name, which is what --record
# then writes into it.
identity_for() {
  local name="$1" fs="$2" declared="${3:-}"
  if [ -n "$declared" ]; then
    printf '%s' "$declared"
    return 0
  fi
  local host
  host=$(basename "$(dirname "$recipe")")
  if [ "$fs" = vfat ]; then serial_of_recipe "$host" "$name"; else uuid_of_recipe "$host" "$name"; fi
}

# fold_uuids <identities-json> — the one place a recipe file's identities are written, in partition
# order and nothing else. --record and --stamp derive them differently; both fold them the same way.
fold_uuids() {
  jq --argjson uuids "$1" '
    .partitions |= (. as $p | [range($p | length)] | map(. as $i | $p[$i] + (if ($uuids[$i] // "") != "" then {uuid: $uuids[$i]} else {} end)))
  ' "$recipe" >"$recipe.identities" ||
    refuse "cannot write the filesystem identities into $recipe"
  mv "$recipe.identities" "$recipe"
}

# stamp_recipe — the identities a blank run would format blank partitions with, put into the recipe
# before any drive exists. They come from identity_for, so a stamp is reproducible, mkfs is told
# exactly them, and --record afterwards finds nothing to fold in. This is what makes a host's closure
# one hash: the recipe file the flake reads stops changing after the first commit.
stamp_recipe() {
  local out=() missing=0 n name fs
  for n in "${!entry_lines[@]}"; do
    [ -n "${uuids[$n]:-}" ] || missing=1
  done
  [ "$missing" = 1 ] || return 0
  for n in "${!entry_lines[@]}"; do
    IFS="$sep" read -r name _label fs _size _type _mnt <<<"${entry_lines[$n]}"
    out+=("$(identity_for "$name" "$fs" "${uuids[$n]:-}")")
  done
  fold_uuids "$(printf '%s\n' "${out[@]}" | jq -R -s -c 'split("\n")[:-1]')"
  printf 'terraform.sh: stamped the filesystem identities into %s — commit it. A drive that already carries other identities is folded by --record, never stamped\n' "$recipe" >&2
}

# A device path that names a partition by the UUID a generated hardware-configuration.nix recorded.
# Formatting is safe only when the run gives mkfs that same UUID: a run that formats a partition with
# some other identity leaves the config pointing at a filesystem that no longer exists.
check_uuid() {
  local node="$1" device="$2" sig="$3" declared="${4:-}"
  [ -n "$sig" ] && return 0
  case "$device" in
  /dev/disk/by-uuid/*)
    [ "${device##*/}" = "$declared" ] ||
      refuse "$device is named by UUID, and formatting $node would give it a UUID the host's hardware-configuration.nix cannot know — declare that uuid in the recipe, or declare the mount by label"
    ;;
  esac
}
