#!/usr/bin/env bash
# terraform.sh — disk management for a host whose drive this flake does NOT own (ADR-b77ec913151f).
#
# disko rewrites the GUID, name and type code of any partition index it names, so it may only run on
# a drive we own alone. A shared drive gets this instead: read the table, adopt the ESP and the root
# partition the host declares, and format a partition only where blkid reports no signature.
#
# It never writes a partition entry: no wipefs, no sfdisk/sgdisk write, no resize. The first megabyte
# of the drive (the partition table) is checksummed before and after, and a run that moved it fails.
# Every destructive step goes through lib/confirm.sh: --force or INSTALL_FORCE=1 is the testing
# override, --dry-run runs nothing, and a run with no terminal is refused.
#
# --emit prints the recipe a drive describes (ADR-2e63b3079610): JSON on stdout, guidance on stderr,
# no write of any kind.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=lib/confirm.sh
. lib/confirm.sh
# shellcheck source=lib/drive-identity.sh
. lib/drive-identity.sh
# shellcheck source=lib/drive-recipe.sh
. lib/drive-recipe.sh
# shellcheck source=lib/drive-table.sh
. lib/drive-table.sh
# shellcheck source=lib/drive-resolve.sh
. lib/drive-resolve.sh
# shellcheck source=lib/drive-mount.sh
. lib/drive-mount.sh
# shellcheck source=lib/drive-emit.sh
. lib/drive-emit.sh
# shellcheck source=lib/drive-verify.sh
. lib/drive-verify.sh
# shellcheck source=lib/drive-owned.sh
. lib/drive-owned.sh

disk=""
mount="/mnt"
root_fs="ext4"
# null means the root's options were never declared, which is what lets mount_opts fall back to the
# filesystem's defaults; "" is a declared choice and means the kernel's defaults.
root_opts=null
root_device=""
esp_device=""
recipe=""
emit=""
verify=""
record=""
stamp=""
owns=false
dry=0
force="${INSTALL_FORCE:-0}"

refuse() {
  printf 'terraform.sh: %s\n' "$*" >&2
  exit 2
}

usage() {
  printf 'usage: terraform.sh [--dry-run] [--force] --recipe <file> [--disk <drive>] [--mount <dir>]\n'
  printf '       terraform.sh [--dry-run] [--force] --disk <drive> --mount <dir> --root-fs <type> --root-device <path> --esp-device <path>\n'
  printf '       terraform.sh --emit [--disk <drive>]   read-only: prints the recipe this drive describes\n'
  printf '       terraform.sh --recipe <file> --verify   read-only: does the drive match the recipe?\n'
  printf '       terraform.sh --recipe <file> --record  write: run the recipe, then fold the filesystem identities it wrote into <file>\n'
  printf '       terraform.sh --recipe <file> --stamp  write: put the identities a blank run would format with into <file>, with no drive present\n'
}

# value — the argument a flag requires. `--disk --record` would otherwise take --record as the device
# and run against a drive that does not exist, printing nothing.
value() {
  local v="${2:-}"
  [ -n "$v" ] && [ "${v#-}" = "$v" ] || refuse "$1 needs a value"
  printf '%s' "$v"
}

while [ $# -gt 0 ]; do
  case "$1" in
  --emit) emit=1 ;;
  --dry-run) dry=1 ;;
  --force) force=1 ;;
  --verify) verify=1 ;;
  --record) record=1 ;;
  --stamp) stamp=1 ;;
  --recipe)
    recipe=$(value "$1" "${2:-}")
    shift
    ;;
  --disk)
    disk=$(value "$1" "${2:-}")
    shift
    ;;
  --mount)
    mount=$(value "$1" "${2:-}")
    # $mount is where this run mounts the target drive's root, and the btrfs switch unmounts it. A
    # staging root of / would take down this machine's own mount tree, so it is never accepted.
    case "$mount" in
    / | /*/) refuse "--mount must be a staging directory, not $mount" ;;
    /*) ;;
    *) refuse "--mount must be an absolute path, not $mount" ;;
    esac
    shift
    ;;
  --root-fs)
    root_fs=$(value "$1" "${2:-}")
    shift
    ;;
  --root-device)
    root_device=$(value "$1" "${2:-}")
    shift
    ;;
  --esp-device)
    esp_device=$(value "$1" "${2:-}")
    shift
    ;;
  --help | -h)
    usage
    exit 0
    ;;
  -*)
    printf 'terraform.sh: unknown flag %s\n' "$1" >&2
    usage >&2
    exit 2
    ;;
  *)
    printf 'terraform.sh: unexpected argument %s\n' "$1" >&2
    usage >&2
    exit 2
    ;;
  esac
  shift
done

# Checked once, up front: every partition-table read below goes through jq, and a table that holds
# no partitions must be reported as an empty table, never as a missing tool.
command -v jq >/dev/null || refuse "jq is required to read the partition table"

# Field separator for the rows jq hands to the read loops below. A tab would not do: read collapses
# consecutive whitespace separators, so a partition with no filesystem label or no GPT name would
# shift every field after it. Unit separator is not whitespace and appears in no path or label.
sep=$'\u001f'

if [ -n "$emit" ]; then emit_recipe; fi

# The recipe (hosts/<host>/terraform.json) is the layout a host declares. It replaces the flags that
# name a filesystem and a device path: the labels it declares become the device names, and the drive
# itself is found by discovery rather than a kernel name that moves between machines.
esp_name="esp"
root_name="root"
claimed=""
if [ -n "$recipe" ]; then read_recipe; fi

# --stamp writes the recipe alone: no drive, no mount, no root. A drive that exists answers to
# identities of its own, and re-cutting them would break the config that already names them, so the
# stamp refuses one and --record is the fold for it.
if [ -n "$stamp" ]; then
  [ -n "$recipe" ] || refuse "--stamp writes identities into a recipe: --recipe is required"
  [ "$dry" = 0 ] || refuse "--stamp edits $recipe; --dry-run writes nothing"
  [ -z "$disk" ] || refuse "--stamp is for a drive that does not exist yet: on a live drive use --record, which folds what it actually carries"
  # An adopted filesystem already answers to an identity of its own, and stamping a derived one over
  # it would name a filesystem the drive does not have. Until --record folds what the drive carries,
  # that recipe's mounts keep naming its partitions by label.
  [ "$owns" = true ] ||
    refuse "--stamp writes identities for partitions this run creates: with owns=false the run adopts filesystems that already carry theirs, so --record folds them and the mounts name the partitions by label"
  stamp_recipe
  exit 0
fi

# The ESP need not be named: a foreign ESP often has no label at all, and the ESP is found by its
# vfat signature or GPT type below (ADR-b77ec913151f). The root must be named, because a blank root
# is formatted and the name is what identifies it afterwards. In owned mode there is no root to find
# yet: the run creates it.
if [ -z "$disk" ] || { [ "$owns" = false ] && [ -z "$root_device" ]; }; then
  usage >&2
  exit 2
fi

command -v sfdisk >/dev/null || refuse "sfdisk is required to read the partition table"
table=$(sfdisk --json "$disk" 2>/dev/null || true)
parts=""
if [ -n "$table" ]; then
  parts=$(printf '%s\n' "$table" | jq -r '(.partitiontable.partitions // [])[] | "\(.node) \(.type)"' 2>/dev/null) ||
    refuse "cannot read the partition table on $disk"
fi
if [ "$owns" = false ]; then
  [ -n "$table" ] ||
    refuse "no partition table on $disk: terraform.sh never partitions a drive it does not own — create the ESP and the root partition first"
  [ -n "$parts" ] || refuse "no partitions on $disk: terraform.sh never partitions a drive it does not own"
fi
nodes=$(printf '%s\n' "$parts" | cut -d' ' -f1)
# The drive's own length is what the layout and the gap maths run on, so a drive whose size cannot be
# read is refused rather than treated as having infinite room. Only a recipe needs it: the flags mode
# adopts partitions that already exist and never sizes anything.
if [ -n "$recipe" ]; then
  disk_bytes=$(lsblk -J -b -o SIZE -- "$disk" 2>/dev/null | jq -r '.blockdevices[0].size // 0')
  [ "${disk_bytes:-0}" -gt 0 ] || refuse "cannot read the size of $disk: free-space maths needs it"
fi

# Owned mode claims the whole drive, so everything already on it has to be something the recipe
# reproduces. Raw filesystem bytes with no table are somebody's data; a DOS table is somebody else's
# layout; a filesystem no entry claims would be erased. Without --force every one of those refuses
# before any write. --force is the operator's answer to the destructive prompt, so a drive that already
# holds a partition table is rewritten over: what is being wiped is named first. A filesystem covering
# the whole drive is not a layout the recipe replaces, so that one stays refused either way.
if [ "$owns" = true ]; then
  if [ -n "$table" ]; then
    table_label=$(printf '%s\n' "$table" | jq -r '.partitiontable.label // "gpt"')
    if [ "$table_label" != gpt ]; then
      [ "$force" = 1 ] ||
        refuse "the partition table on $disk is $table_label, not gpt: owns=true rewrites the table, and a DOS table is somebody else's layout"
      say "$disk holds a $table_label table: --force replaces it with the recipe's gpt layout"
    fi
  else
    raw=$(blkid -o value -s TYPE "$disk" 2>/dev/null || true)
    [ -z "$raw" ] || refuse "$disk holds $raw across the whole drive: owns=true would wipe a filesystem no recipe entry claims"
  fi
  while read -r node _type; do
    [ -n "$node" ] || continue
    sig=$(signature "$node")
    [ -n "$sig" ] || continue
    case "$claimed" in
    *"$sep$sig$sep"*) ;;
    *)
      [ "$force" = 1 ] ||
        refuse "$node holds $sig, which no entry of the recipe claims: owns=true claims the whole drive"
      say "$node holds $sig: --force wipes it and lays the recipe's layout over it"
      ;;
    esac
  done <<<"$parts"
fi

# --verify is read-only: it reports whether the drive currently satisfies the recipe, and writes
# nothing.
if [ -n "$verify" ]; then
  verify_recipe
  printf 'terraform: recipe satisfied on %s\n' "$disk"
  exit 0
fi

# --record is a run, not a mode: the reproduction happens first and the record is its last act, so a
# drive that was never laid out is never recorded as if it were. What it checks is settled here, so a
# run that cannot record refuses before a single sector is written.
if [ -n "$record" ]; then
  [ -n "$recipe" ] || refuse "--record folds a recipe onto the drive it installed: --recipe is required"
  [ "$dry" = 0 ] || refuse "--record edits $recipe; --dry-run writes nothing"
fi

if [ "$owns" = true ]; then
  owned_run
  if [ -n "$record" ]; then record_recipe; fi
  exit 0
fi

# The ESP is the partition the host's /boot names when that name resolves here; failing that, the
# one already holding a vfat signature, and failing that a blank one whose GPT type says FAT32 or an
# ESP. Anything else on the drive is not ours to look at.
# Flags mode names a filesystem and two device paths; a recipe names entries, and every entry is
# resolved below rather than by a device path that moves between machines.
decision() { [ -n "$1" ] && printf 'adopt' || printf 'format %s' "$2"; }
add_pending() { pending+=("$1$sep$2$sep$3$sep${4:-}"); }
esp=""
esp_uuid=""
esp_sig=""
root_part=""
root_sig=""
root_uuid=""
pending=()
plan=()
if [ -z "$recipe" ]; then
  # The ESP is the partition the host's /boot names when that name resolves here; failing that, the
  # one already holding a vfat signature, and failing that a blank one whose GPT type says ESP. A
  # blank Basic Data partition is not a candidate: it says nothing about what it should hold, and
  # formatting one would build a boot partition out of somebody else's reserved space.
  esp=$(declared_node "$esp_device")
  if [ -z "$esp" ]; then
    while read -r node type; do
      [ -n "$node" ] || continue
      if [ "$(signature "$node")" = vfat ]; then
        esp="$node"
        break
      fi
    done <<<"$parts"
    if [ -z "$esp" ]; then
      while read -r node type; do
        [ -n "$node" ] || continue
        case "${type^^}" in
        C12A7328-F81F-11D2-BA4B-00A0C93EC93B | C12A7EA9-344C-4175-A575-202976385741)
          esp="$node"
          break
          ;;
        esac
      done <<<"$parts"
    fi
  fi
  [ -n "$esp" ] ||
    refuse "no FAT partition on $disk: the host's /boot needs a vfat ESP, and terraform.sh will not create one"

  esp_sig=$(signature "$esp")
  if [ -n "$esp_sig" ] && [ "$esp_sig" != vfat ]; then
    refuse "the ESP candidate $esp holds $esp_sig, not vfat: it is not ours to reformat"
  fi

  # The root partition is the one the host's mount names when that name resolves here; failing that,
  # the one carrying the filesystem the host declared. A blank one is a candidate only if its GPT type
  # says a Linux filesystem, so an MSR, an NTFS volume or a swap partition is never picked, and never
  # formatted.
  root_part=$(declared_node "$root_device")
  if [ -z "$root_part" ]; then
    find_root "$parts" "$root_fs" || true
  fi
  if [ -n "$root_part" ]; then
    root_sig=$(signature "$root_part")
    [ -z "$root_sig" ] || [ "$root_sig" = "$root_fs" ] ||
      refuse "$root_part, which $root_device names, holds $root_sig, not $root_fs: it is not ours to mount"
  fi
  if [ -z "$root_part" ]; then
    refuse "no partition on $disk holds $root_fs${seen:+ ($seen)}: a partition another OS owns is never the target, and terraform.sh will not create one"
  fi
  add_pending "$esp" vfat "$esp_device"
  add_pending "$root_part" "$root_fs" "$root_device"
  plan+=("$esp_name: $(decision "$esp_sig" vfat)")
  plan+=("$root_name: $(decision "$root_sig" "$root_fs")")
fi

# Recipe mode: resolve every entry, append the ones nothing describes, then treat each resolved
# partition the same way — adopt what holds a filesystem, format only what blkid reports blank.
if [ -n "$recipe" ]; then
  sorted_parts=$(printf '%s\n' "$table" | jq -r '(.partitiontable.partitions // []) | sort_by(.start) | .[] | "\(.start) \(.size)"') ||
    refuse "cannot read the partition table on $disk"
  while read -r start size; do
    [ -n "$start" ] || continue
    gap_start+=("$start")
    gap_sects+=("$size")
  done < <(free_gaps)
  resolve_entries
  # On a drive this host does not own, the ESP is adopted, never appended: adding a boot partition to
  # somebody else's drive is a partition-table change terraform.sh never makes, and appending one
  # before refusing would leave the drive changed with nothing installed. So the ESP is settled here,
  # before a single sector is written.
  esp_idx=""
  for n in "${!entry_lines[@]}"; do
    IFS="$sep" read -r name _ <<<"${entry_lines[n]}"
    [ "$name" = "$esp_name" ] && esp_idx="$n"
  done
  if [ "$owns" != true ] && [ -n "$esp_idx" ] && [ -z "${resolved[$esp_idx]}" ]; then
    refuse "recipe entry $esp_name matches no partition on $disk: $(esp_offers) — declare the label or GPT name the ESP on this drive actually carries"
  fi
  place_creations
  # A dry run plans and writes nothing, so the entries it creates stay creates with no partition.
  if [ "$dry" = 0 ]; then append_creations; fi
  for n in "${!entry_lines[@]}"; do
    node="${resolved[n]}"
    [ -n "$node" ] || continue
    IFS="$sep" read -r name label fs _size _type _mnt <<<"${entry_lines[n]}"
    sig=$(signature "$node")
    plan+=("$name: $(decision "$sig" "$fs")")
    add_pending "$node" "$fs" "${label:+/dev/disk/by-label/$label}" "$(identity_for "$name" "$fs" "${uuids[$n]:-}")"
    case "$name" in
    "$esp_name")
      esp="$node"
      esp_sig="$sig"
      esp_uuid="${uuids[$n]:-}"
      ;;
    "$root_name")
      root_part="$node"
      root_sig="$sig"
      root_fs="$fs"
      root_uuid="${uuids[$n]:-}"
      ;;
    esac
  done
  # A creation has no node yet, so it resolves to nothing; that is the plan, not a refusal. Only a
  # run that is about to write needs both ends to exist.
  [ -n "$esp" ] || [ "$dry" = 1 ] || refuse "recipe entry $esp_name resolves to no partition on $disk: nothing here is the host's /boot"
  [ -n "$root_part" ] || [ "$dry" = 1 ] || refuse "recipe entry $root_name resolves to no partition on $disk: the root has nowhere to live"
fi

before=$(table_checksum_of "$disk")
before_entries=""
[ -z "$recipe" ] || before_entries=$(printf '%s\n' "$table" | jq -c '.partitiontable.partitions')
# The uuid a recipe declares belongs to the entry that declares it, so it is read by entry index
# (captured when the entry resolves) rather than by position in the uuid list.
check_uuid "$esp" "$esp_device" "$esp_sig" "$esp_uuid"
[ -n "$root_sig" ] || root_sig=$(signature "$root_part")
check_uuid "$root_part" "$root_device" "$root_sig" "$root_uuid"

# What this run will do, read-only, before any of it.
printf 'terraform: drive %s\n' "$disk"
for line in "${plan[@]}"; do printf '%s\n' "$line"; done

for entry in "${pending[@]}"; do
  IFS="$sep" read -r node fs device identity <<<"$entry"
  format_blank "$node" "$fs" "$device" "$(signature "$node")" 0 "$identity" || exit 2
done

# Nothing that already existed may have moved: a recipe run may only add entries, and flags mode may
# not touch the table at all.
if [ -n "$recipe" ]; then
  after=$(sfdisk --json "$disk" 2>/dev/null) || refuse "cannot re-read the partition table on $disk after the run"
  [ "$(printf '%s\n' "$after" | jq -c ".partitiontable.partitions[:$(printf '%s\n' "$before_entries" | jq 'length')]")" = "$before_entries" ] ||
    refuse "the partition entries that already existed on $disk moved during the run, which is never allowed"
elif [ "$(table_checksum_of "$disk")" != "$before" ]; then
  printf 'terraform.sh: the partition table moved during the run, which must never happen\n' >&2
  exit 2
fi

# Mounting is not destructive, so it is not prompted. deploy reads the same precondition.
if findmnt -n -o SOURCE "$mount" >/dev/null 2>&1; then
  say "$mount already mounted — adopted, not rebuilt"
else
  opts=$(mount_opts "$root_fs" "$root_opts")
  # mount refuses a target that is not a directory: an install medium whose root is tmpfs has
  # no /mnt at all, so the mount root gets the same mkdir mount_extra does for its siblings.
  run mkdir -p "$mount"
  if [ -n "$opts" ]; then
    run mount -t "$root_fs" -o "$opts" "$root_part" "$mount"
  else
    run mount -t "$root_fs" "$root_part" "$mount"
  fi
fi

say "terraform: adopted ESP $esp (${esp_sig:-vfat, newly formatted}), root $root_part (${root_sig:-$root_fs, newly formatted})"

# deploy writes the boot loader into efiSysMountPoint, so the ESP has to be mounted where the config
# names it.
if [ -n "$esp" ]; then
  mount_extra "$esp" "$mount/boot" vfat
fi

# The run is not finished until the drive is re-read (spec: verification is the third use of the same
# routine). Flags mode names a filesystem and a device path rather than declaring a recipe, so there
# is nothing to verify against, and a dry run wrote nothing to re-read.
if [ -n "$recipe" ] && [ "$dry" = 0 ]; then
  verify_recipe
  verify_mount "$root_part"
fi

if [ -n "$record" ]; then record_recipe; fi
