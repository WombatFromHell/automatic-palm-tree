#!/usr/bin/env bash
# owned_run — reproduce a whole drive (ADR-b77ec913151f owned mode): one fresh GPT laid out to the
# recipe's sizes, then the filesystems the recipe names, then the staging mount. The table write and
# every mkfs sit behind a confirm of their own; --force is the only non-interactive answer.
#
# Each function reads and writes globals terraform.sh owns: the drive, the recipe rows, --dry-run and
# --force. shellcheck reads one file at a time, so neither side of that is visible from here.
# shellcheck disable=SC2154,SC2034

owned_run() {
  local name label fs size type mnt need sect pos plan node i src root_node adopted declared current opts want_sub
  pos=$align
  plan=""
  while IFS="$sep" read -r name label fs size type mnt; do
    [ -n "$name" ] || continue
    [ -n "$size" ] || refuse "owns=true needs a size on $name: a partition being created cannot be sizeless"
    need=$(size_bytes "$size")
    if [ "$need" = rest ]; then
      sect=$((disk_bytes / 512 - align - pos))
    else
      sect=$((need / 512))
    fi
    printf '%s: create %s (%s)\n' "$name" "$size" "$fs"
    plan="$plan$name$sep$pos$sep$sect$sep$(type_guid "${type:-$(default_type "$fs")}")$sep${label:-$name}$sep$fs$sep$mnt"$'\n'
    pos=$(((pos + sect + align - 1) / align * align))
  done <<<"$entries"
  [ "$pos" -le $((disk_bytes / 512 - align)) ] ||
    refuse "the layout the recipe declares needs more than $disk holds: resize is never attempted"

  # The table is written only when the drive does not already hold exactly the layout the recipe
  # declares. Reproducing a layout that is already there changes nothing, and rewriting a table whose
  # partitions are mounted is what sfdisk refuses outright -- which is how a second run of the same
  # recipe used to die.
  declared=$(printf '%s\n' "$plan" | jq -R -s -c '
    split("\n") | map(select(length > 0)) |
    map(split("\u001f") | {start: (.[1] | tonumber), size: (.[2] | tonumber), type: .[3], name: .[4]})')
  adopted=0
  if [ -n "$table" ]; then
    current=$(printf '%s\n' "$table" | jq -c '
      .partitiontable.partitions | map({start, size, type: (.type | ascii_upcase), name})' 2>/dev/null || true)
    [ "$current" = "$declared" ] && adopted=1
  fi

  if [ "$adopted" = 1 ]; then
    say "$disk already holds the layout the recipe declares — the table is not rewritten"
  else
    src=$(findmnt -n -o SOURCE "$mount" 2>/dev/null || true)
    if [ -n "$src" ]; then
      case "$src" in
      "$disk"*) refuse "$mount is mounted from $src: unmount it before terraform.sh rewrites the table on $disk" ;;
      esac
    fi
    confirm "write a fresh GPT partition table on $disk: every partition currently on it is gone" || exit 2
    # sfdisk takes the layout on stdin. A here-string rather than a pipe: in a dry run nothing reads
    # stdin, and a pipe would kill the writer with SIGPIPE. --force is what lets sfdisk overwrite a
    # table that is already there; without it sfdisk asks a question this run has no terminal to answer.
    layout=$(while IFS="$sep" read -r _name start sect type _label _fs _mnt; do
      [ -n "$_name" ] || continue
      printf '%s %s %s\n' "$start" "$sect" "$type"
    done <<<"$plan")$'\n'
    sf=()
    if [ "$force" = 1 ]; then sf+=(--force); fi
    run sfdisk "${sf[@]}" -X gpt "$disk" <<<"$layout"

    # Partition nodes only exist once the table is written, and their names are the kernel's, not ours
    # to guess. In a dry run there is no table to read, so the plan is printed against placeholder names.
    if [ "$dry" = 1 ]; then
      table=''
    else
      table=$(sfdisk --json "$disk" 2>/dev/null) || refuse "sfdisk wrote no readable partition table on $disk"
    fi
  fi
  parts=$(printf '%s\n' "$table" | jq -r '.partitiontable.partitions[] | "\(.node) \(.type)"')
  i=0
  root_node=""
  while IFS="$sep" read -r name start sect type label fs mnt; do
    [ -n "$name" ] || continue
    if [ "$dry" = 1 ]; then
      node="${disk}p$((i + 1))"
    else
      node=$(printf '%s\n' "$table" | jq -r ".partitiontable.partitions[$i].node")
    fi
    # An adopted table already carries the names the recipe declares; setting them again would be a
    # write to a partition this run did not create.
    if [ "$adopted" = 0 ]; then
      run sfdisk --part-label "$disk" "$((i + 1))" "$label" >/dev/null
    fi
    sig=$(signature "$node")
    # owns=true claims the partition, so anything in it that is not the filesystem the recipe declares
    # is this run's to overwrite -- with mkfs -f, because a rewritten table leaves the old superblocks.
    fresh=0
    if [ "$sig" != "$fs" ]; then fresh=1; fi
    if [ "$mnt" = / ]; then
      root_node="$node"
    fi
    format_blank "$node" "$fs" "/dev/disk/by-label/$label" "$sig" "$fresh" "$(identity_for "$name" "$fs" "${uuids[$i]:-}")" || exit 2
    i=$((i + 1))
  done <<<"$plan"
  [ -n "$root_node" ] || refuse "recipe declares no partition mounting /"

  # Mounting is not destructive, so it is not prompted.
  opts=$(mount_opts "$root_fs" "$root_opts")
  mounted_now=0
  # mount refuses a target that is not a directory: an install medium whose root is tmpfs
  # has no /mnt at all, so the mount root gets the same mkdir mount_extra does for its
  # siblings — creating a directory is not a destructive step.
  run mkdir -p "$mount"
  if findmnt -n -o SOURCE "$mount" >/dev/null 2>&1; then
    say "$mount already mounted — adopted, not rebuilt"
  else
    if [ -n "$opts" ]; then
      run mount -t "$root_fs" -o "$opts" "$root_node" "$mount"
    else
      run mount -t "$root_fs" "$root_node" "$mount"
    fi
    mounted_now=1
  fi

  # The tree is the content of the root filesystem, so an adopted root that lacks it is the same gap
  # the host's config would hit at boot: @ is what / mounts, @nix is where deploy puts the store, and
  # the others are mounts the config declares. Creation is idempotent (`show` first), and the
  # siblings of @ can only be made with the filesystem root mounted, so the mount is switched here
  # rather than trusted.
  if [ "$root_fs" = btrfs ] && [ "$dry" = 0 ]; then
    parse_mount "$mount"
    [ -z "$MOUNT_DEV" ] || [ "$MOUNT_DEV" = "$root_node" ] ||
      refuse "$mount is mounted from ${MOUNT_DEV:-nothing}, not the root partition $root_node: terraform.sh will not lay a subvolume tree into somebody else's mount"
    if [ "$MOUNT_SUB" = @ ]; then
      say "$mount already mounted from ${root_node}[/@] — tree live, nothing to switch"
    else
      # Only a mount of $root_node is ever unmounted here: the guard above refuses anything else that
      # sits at $mount, so a live host's own root or another install's volume is never taken down. A
      # plain-root mount of this drive is the deploy stage's staging mount, and switching it is the
      # point of this branch.
      # -R, not plain umount: every sibling of @ hangs below $mount, and umount refuses a busy
      # target — which is how a second run on a drive staged without @ died before recording anything.
      if [ -n "$MOUNT_DEV" ]; then
        run umount -R "$mount"
      fi
      run mount -t btrfs "$root_node" "$mount"
      create_subvolumes "$mount"
      run umount -R "$mount"
      run mount -t btrfs -o "subvol=@${opts:+,$opts}" "$root_node" "$mount"
    fi
    want_sub="@"
    # Creating the tree is only half of staging. Every mount of a sibling is a mount the host's config
    # declares, and an unmounted one is a boot failure rather than a cosmetic gap: deploy writes
    # the closure into @nix and the ssh keys into @home, and the boot mount of an empty @nix over
    # /nix hides them, so stage 2's init is not in /nix/store and systemd lands in
    # emergency.target. The root's own mount is already live at $mount, so only the siblings are
    # mounted here, each with the root's options. mount_extra brings the mkdir, the adopt-if-mounted
    # guard and --dry-run for free.
    for sub in $subvolume_tree; do
      if [ "${sub#*:}" = / ]; then continue; fi
      mount_extra "$root_node" "$mount${sub#*:}" btrfs "subvol=${sub%%:*}${opts:+,$opts}"
    done
    mounted_now=1
  fi

  # Every other mount the recipe declares lives under $mount too, so the installer has an ESP to
  # write its boot loader into.
  i=0
  while IFS="$sep" read -r entry_name _p _s _t _l entry_fs entry_mnt; do
    [ -n "$entry_name" ] || continue
    if [ "$dry" = 1 ]; then
      node="${disk}p$((i + 1))"
    else
      node=$(printf '%s\n' "$table" | jq -r ".partitiontable.partitions[$i].node")
    fi
    i=$((i + 1))
    [ -n "$entry_mnt" ] && [ "$entry_mnt" != / ] || continue
    mount_extra "$node" "$mount$entry_mnt" "$entry_fs" "$(recipe_opts "$entry_name")"
  done <<<"$plan"

  # A dry run wrote nothing, so there is no drive to re-read: the plan printed above is the answer.
  if [ "$dry" = 1 ]; then return; fi
  verify_recipe
  # Only a mount this run made is checked: a mount it adopted belongs to whoever set it up.
  if [ "$mounted_now" = 1 ]; then
    verify_mount "$root_node" "${want_sub:-}"
  fi
}
