#!/usr/bin/env bash
# Formatting blank partitions and mounting what a run has: per-filesystem mount options, mkfs per
# filesystem, the btrfs subvolume tree, and what a staging mount actually resolves to.
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

# mount_opts <fs> [declared] — the options a mount of <fs> is made with, taken from what
# hosts/methyl-nixos/nixos.nix declares for a btrfs UEFI host: every subvolume of the btrfs root is
# mounted noatime,compress=zstd (atime writes cost I/O on a store that is read constantly, and zstd
# is what that host already compresses with), an xfs root is mounted noatime with a 256k log buffer
# and no quota (the log buffer is where xfs spends its journal writes, and quotas are not used here),
# and a vfat ESP is mounted with the 0077 masks so the boot loader files are not world-readable. A
# recipe entry's own options win; ext4 gets noatime only, and takes the kernel's for everything else.
# An entry that declares "options": "" wins too — it means the kernel's defaults, not this fallback.
mount_opts() {
  local declared=${2-null}
  if [ "$declared" != null ]; then
    printf '%s\n' "$declared"
    return
  fi
  case "$1" in
  ext4) printf 'noatime\n' ;;
  btrfs) printf 'noatime,compress=zstd\n' ;;
  xfs) printf 'noatime,logbsize=256k,noquota\n' ;;
  vfat) printf 'fmask=0077,dmask=0077\n' ;;
  esac
}

# mount_extra <node> <dir> <fs> [declared options] — mount a partition under the mount root. Mounting
# is not destructive, so it is never prompted, and a mount that is already there is adopted. deploy
# needs every mount the host declares present: nixos-install writes the boot loader into
# efiSysMountPoint, and systemd-boot refuses a /boot that is not a mount.
mount_extra() {
  local node="$1" dir="$2" fs="$3" opts
  opts=$(mount_opts "$3" "${4-null}")
  # The mount point has to exist before anything can be mounted on it, and an empty directory on a
  # filesystem being installed onto is not a destructive step.
  run mkdir -p "$dir"
  if findmnt -n -o SOURCE "$dir" >/dev/null 2>&1; then
    say "$dir already mounted — adopted, not rebuilt"
    return
  fi
  # The type is named, never guessed: a device formatted moments ago can still read as blank, and a
  # guess walks /proc/filesystems and hands the options to whichever helper it lands on first.
  if [ -n "$opts" ]; then
    run mount -t "$fs" -o "$opts" "$node" "$dir"
  else
    run mount -t "$fs" "$node" "$dir"
  fi
}

# recipe_opts <name> — the options string a recipe entry declares. "null" is printed when the entry
# declares none, which is what mount_opts reads as "use the per-filesystem defaults"; an entry that
# declares "options": "" prints the empty string, which means the kernel's defaults.
recipe_opts() {
  [ -n "$recipe" ] || return 0
  jq -r --arg n "$1" '.partitions[] | select(.name == $n) | (if .options == null then "null" else .options end)' "$recipe" 2>/dev/null || true
}

# Format a blank partition, and only a blank one. The identity is the one the recipe declares (or
# derives), so the filesystem that comes out of mkfs answers to a name the recipe already knows.
format_blank() {
  local node="$1" fs="$2" device="$3" sig="$4" fresh="${5:-0}" identity="${6:-}"
  # A partition already holding the filesystem the recipe declares is adopted, not formatted.
  [ -n "$sig" ] && [ "$sig" = "$fs" ] && return 0
  # A partition holding some other filesystem is formatted only where this run owns it: a partition
  # freshly created under a new table (the old table's superblocks stay in those bytes), or an owned
  # drive whose partition carries the wrong filesystem. On a shared drive it is somebody else's data,
  # so it is left alone and verification refuses the drive.
  [ -n "$sig" ] && [ "$fresh" = 0 ] && return 0

  local label=""
  case "$device" in /dev/disk/by-label/*) label="${device##*/}" ;; esac

  confirm "format $node as $fs: every byte currently in it is gone" || return 2

  local args=()
  case "$fs" in
  vfat)
    # mkfs.fat has no force flag: it writes over whatever is there.
    args=(-F 32)
    [ -n "$label" ] && args+=(-n "$label")
    # -i is mkfs.fat's volume id, which blkid reports as this partition's UUID in the form
    # XXXX-XXXX; mkfs.fat itself takes the bare hex number, so the dash is stripped here.
    [ -n "$identity" ] && args+=(-i "${identity//-/}")
    ;;
  ext4)
    args=(-q)
    [ -n "$label" ] && args+=(-L "$label")
    # -U is what makes the filesystem answer to the uuid the recipe declares, rather than one mkfs
    # invents and the recipe can only learn after the fact.
    [ -n "$identity" ] && args+=(-U "$identity")
    # -F (not -f) is what lets mkfs.ext4 write over a partition that still carries a superblock.
    [ "$fresh" = 1 ] && args+=(-F)
    ;;
  xfs)
    # -f is what lets a fixture format a slice that is a regular file, and what lets a real one write
    # over a partition whose old superblock is still in place.
    if [ -f "$node" ] || [ "$fresh" = 1 ]; then args+=(-f); fi
    [ -n "$label" ] && args+=(-L "$label")
    [ -n "$identity" ] && args+=(-m "uuid=$identity")
    ;;
  btrfs)
    # mkfs.btrfs refuses a partition that still carries another filesystem's superblock.
    [ "$fresh" = 1 ] && args+=(-f)
    [ -n "$label" ] && args+=(-L "$label")
    [ -n "$identity" ] && args+=(-U "$identity")
    ;;
  *) refuse "terraform.sh does not know how to format $fs" ;;
  esac
  run "mkfs.$fs" "${args[@]}" "$node"
}

# subvolume_tree — the tree a recipe that declares none gets: the names the host's config mounts
# today, held here until the recipe carries them (ADR-887173ed9424 keeps them host-side). Each entry
# is <subvolume>:<where it is mounted>. A recipe that declares its own tree replaces this just below,
# and tests/vm-fixture.nix reads this line as the drift guard against the fixture's tree.
subvolume_tree="@:/ @home:/home @nix:/nix @log:/var/log @cache:/var/cache @snapshots:/.snapshots @swap:/var/lib/swap"

# create_subvolumes <dir> — lay that tree down under a mount of the filesystem's own root. Each one
# is asked for with `btrfs subvolume show` first, so a tree that already exists is adopted rather
# than recreated.
create_subvolumes() {
  local sub path parent
  for sub in $subvolume_tree; do
    path="$1/${sub%%:*}"
    # A nested subvolume needs its parent directory; the top-level ones sit in a root that already
    # has it, and mkdir -p of an existing directory is not a destructive step.
    parent=${sub#*:}
    parent=${parent%/*}
    [ "$parent" = / ] || run mkdir -p "$1$parent"
    run btrfs subvolume show "$path" >/dev/null 2>&1 || run btrfs subvolume create "$path"
  done
}

# What a mount resolves to: MOUNT_DEV is the device, MOUNT_SUB the subvolume a btrfs mount names after
# it. findmnt writes a subvolume mount as `<device>[/@name]`, where the leading slash is the filesystem
# root's rather than part of the name the recipe declares; both are empty when nothing is mounted.
parse_mount() {
  local src
  src=$(findmnt -n -o SOURCE "$1" 2>/dev/null || true)
  MOUNT_DEV=${src%%\[*}
  case "$src" in
  *\]*) MOUNT_SUB=${src#*\[} ;;
  *) MOUNT_SUB="" ;;
  esac
  MOUNT_SUB=${MOUNT_SUB%]}
  MOUNT_SUB=${MOUNT_SUB#/}
}

# The staging mount has to resolve to the root entry, not to something else that happens to sit at
# that directory (a scratch tmpfs, another install's volume).
verify_mount() {
  parse_mount "$mount"
  # A subvolume mount reports the subvolume alongside the device (`/dev/loop1p2[/@]`). The device is
  # always compared; when the caller names the subvolume / must mount it is compared too, because a
  # mount of the plain filesystem root is not the mount the config boots from.
  [ "$MOUNT_DEV" = "$1" ] ||
    refuse "the staging mount $mount resolves to ${MOUNT_DEV:-nothing}, not the root partition $1"
  [ -z "${2:-}" ] || [ "$MOUNT_SUB" = "$2" ] ||
    refuse "the staging mount $mount is ${MOUNT_SUB:-the filesystem root}, not $2, which is what the config mounts at /"
}
