#!/usr/bin/env bash
# Reading the recipe a host declares (hosts/<host>/terraform.json): every shape it may declare is
# refused here, up front, so a run never writes against something that cannot mean what it says.
# Sourced by terraform.sh, which owns --dry-run/--force and the drive state.
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

# read_recipe — the checks, plus the entry rows and uuid list the run reads them into.
read_recipe() {
  [ -f "$recipe" ] || refuse "recipe $recipe does not exist"
  owns=$(jq -r '.owns // false' "$recipe")
  case "$owns" in
  true | false) ;;
  *) refuse "recipe owns must be true or false, not $owns" ;;
  esac
  # Mount options are declared per partition as a comma list, the same list disko's mountOptions
  # holds. A space would reach mount as two separate arguments, so it is refused here rather than
  # passed on to fail later.
  declared_opts=$(jq -r '[.partitions[] | .options // empty] | join(",")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  case "$declared_opts" in
  *" "*) refuse "recipe options must be a comma-separated list, not \"$declared_opts\"" ;;
  esac
  # Options that only one filesystem takes are refused on a partition that is not that filesystem:
  # mount would hand them to a filesystem with no such parameter and fail on an unknown option. The
  # fallback in mount_opts is already scoped by filesystem; this is the declared case. quota is not
  # in the list because ext4 takes it too.
  mismatched=$(jq -r '[.partitions[] | select(.fs != "btrfs") | select((.options // "") | test("compress=|subvol=|datacow|space_cache|ssspread|flushoncommit")) | "\(.name): \(.options)"] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$mismatched" ] || refuse "the recipe mounts a non-btrfs partition with btrfs options — $mismatched"
  mismatched=$(jq -r '[.partitions[] | select(.fs != "xfs") | select((.options // "") | test("logbsize=|inode64")) | "\(.name): \(.options)"] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$mismatched" ] || refuse "the recipe mounts a non-xfs partition with xfs options — $mismatched"
  root_opts=$(jq -r '.partitions[] | select(.mount == "/") | (.options // "null")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  # A UUID becomes part of a device name, so a slash or a space is refused here — the same rule
  # lib/filesystems.nix enforces at eval. The UUIDs sit beside the recipe's partition order rather
  # than in the entry row, so the plan loops that read that row do not change shape.
  bad_uuid=$(jq -r '[.partitions[] | select((.uuid // "") != "") | select(.uuid | test("^[A-Za-z0-9][A-Za-z0-9-]*$") | not) | "\(.name): \(.uuid)"] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$bad_uuid" ] || refuse "recipe declares a uuid that is not a filesystem UUID — $bad_uuid"
  # Subvolumes are content of one filesystem, so they are declared on the partition that mounts /, and
  # only there: terraform.sh stages a tree under the mount root and nowhere else. A drive this host
  # does not own is never given one.
  bad_tree=$(jq -r '[.partitions[] | select(.subvolumes != null) | select(.mount != "/" or .fs != "btrfs") | "\(.name): \(.fs) at \(.mount // "no mount")"] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$bad_tree" ] || refuse "the recipe declares subvolumes on $bad_tree — only the btrfs partition mounting / can carry a tree"
  if [ "$owns" != true ]; then
    shared_tree=$(jq -r '[.partitions[] | select(.subvolumes != null) | .name] | join("; ")' "$recipe") ||
      refuse "cannot read recipe $recipe"
    [ -z "$shared_tree" ] ||
      refuse "the recipe declares subvolumes on $shared_tree of a drive this host does not own: terraform.sh never lays a subvolume tree on a shared drive"
  fi
  # A subvolume name is a directory component and its mount is a path the host reads, so both are
  # shapes rather than strings: a slash in a name would build a path below a directory this run does
  # not own, a relative path would be concatenated onto the mount root, and a space would split the
  # tree's entries apart. `@` mounted at `/` is the
  # mount the config boots from, so a declared tree has to carry it.
  bad_sub=$(jq -r '[.partitions[] as $p | ($p.subvolumes // [])[] | select((.name != "@" and (.name | test("^@?[A-Za-z0-9._-]+$") | not)) or (.mount | test("^/[A-Za-z0-9._/-]*$") | not) or (.mount != "/" and (.mount | test("/$"))) or (.mount | test("(^|/)\\.\\.(/|$)")) or ((.boot // false) | type != "boolean")) | "\($p.name): \(.name) at \(.mount // "no mount")"] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$bad_sub" ] || refuse "the recipe declares a subvolume with a name or path terraform.sh will not build — $bad_sub"
  doubled=$(jq -r '[.partitions[] | (.subvolumes // [])[] | .name] | group_by(.) | map(select(length > 1) | .[0]) | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$doubled" ] || refuse "the recipe declares the same subvolume twice — $doubled"
  # A subvolume path may not collide with a partition path: two mounts of one directory silently
  # overwrite each other. The root partition's own `/` is excluded, because `@` mounted at `/` is the
  # same mount replacing it, not a second one.
  doubled=$(jq -r '[.partitions[] | select(.mount != null and .mount != "" and .mount != "/") | .mount] + [.partitions[] | (.subvolumes // [])[] | .mount] | group_by(.) | map(select(length > 1) | .[0]) | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$doubled" ] || refuse "the recipe mounts the same path twice — $doubled"
  root_sub=$(jq -r '[.partitions[] | (.subvolumes // [])[] | select(.mount == "/") | .name] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  # mount takes subvol= once and keeps the last one silently, so an entry that declares a tree cannot
  # also carry subvol= in its options.
  subvol_opts=$(jq -r '[.partitions[] | select(.subvolumes != null) | select((.options // "") | test("subvol=")) | .name] | join("; ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  [ -z "$subvol_opts" ] ||
    refuse "the entry declaring a subvolume tree also declares subvol= in its options — $subvol_opts: one mount cannot take subvol= twice"
  declared_tree=$(jq -r '[.partitions[] | (.subvolumes // [])[] | "\(.name):\(.mount)"] | join(" ")' "$recipe") ||
    refuse "cannot read recipe $recipe"
  if [ -n "$declared_tree" ]; then
    # The config mounts `/` from subvol=@, so a tree that does not carry it would leave the plain
    # filesystem root live at / while the host reads a subvolume nobody mounted.
    [ "$root_sub" = "@" ] ||
      refuse "a declared subvolume tree must carry @ mounted at /, the mount the config boots from — ${root_sub:-none}"
    subvolume_tree="$declared_tree"
  fi
  uuid_lines=$(jq -r '.partitions[] | .uuid // ""' "$recipe" 2>/dev/null) ||
    refuse "cannot read recipe $recipe"
  uuids=()
  while IFS= read -r uuid; do uuids+=("$uuid"); done <<<"$uuid_lines"
  entries=$(jq -r '.partitions[] | "\(.name)\u001f\(.label // "")\u001f\(.fs)\u001f\(.size // "")\u001f\(.type // "")\u001f\(.mount // "")"' "$recipe" 2>/dev/null) ||
    refuse "cannot read recipe $recipe"
  [ -n "$entries" ] || refuse "recipe $recipe declares no partitions"
  roots=0
  entry_lines=()
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$line" ]; then entry_lines+=("$line"); fi
  done <<<"$entries"
  while IFS="$sep" read -r name label fs size type mnt; do
    case "$fs" in
    ext4 | vfat | btrfs | xfs) ;;
    *) refuse "recipe declares $fs, which terraform.sh does not know how to format" ;;
    esac
    if [ "$mnt" = "/" ]; then
      roots=$((roots + 1))
      root_fs="$fs"
      root_name="${name:-root}"
      [ -n "$label" ] && root_device="/dev/disk/by-label/$label"
    elif [ "$fs" = vfat ]; then
      esp_name="${name:-esp}"
      [ -n "$label" ] && esp_device="/dev/disk/by-label/$label"
    fi
    claimed="$claimed$sep$fs$sep"
  done <<<"$entries"
  [ "$roots" = 1 ] || refuse "recipe must declare exactly one partition mounting / (found $roots)"
  # The root must be labelled because mkfs is what creates that label. The ESP need not be: a foreign
  # ESP usually has no label at all, and the run finds it by its vfat signature or GPT type, which
  # ADR-b77ec913151f already allows.
  [ -n "$root_device" ] || refuse "recipe must label the partition mounting /"
  [ -z "$disk" ] && disk=$(jq -r '.disk // ""' "$recipe" 2>/dev/null || true)
  if [ "$owns" = true ]; then
    # A wipe cannot be guessed. Nothing on a drive that is about to be erased identifies it, so the
    # drive has to be named by the recipe or by --disk. --stamp writes no sectors, so it needs none.
    [ -n "$disk" ] || [ -n "$stamp" ] || refuse 'owns=true wipes the whole drive: name it with --disk or a "disk" field'
  elif [ -z "$disk" ] && [ -z "$stamp" ]; then
    # A stamp writes no sectors, so it never needs a drive discovered.
    disk=$(discover_disk)
  fi
}
