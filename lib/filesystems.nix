# Mount description helpers: one defaults attrset, one short entry per mount, so a host
# repeats a device and fsType once. Filesystem-agnostic: everything except the sugar keys
# below passes straight through to the target attrset.
#
# `options` is a list; an entry's `options` replaces the defaults' (NixOS semantics, keeps
# `/boot` on vfat correct), so overriding it means restating the whole list — including any
# `subvol=…` it wants. `extraOptions` is the append half: it adds to whatever is there, defaults
# first then entry, and never replaces. `subvol` is sugar for one trailing `subvol=…` option, and
# an option already written in `options` is not repeated. Sugar keys may sit in defaults or on an
# entry.
{
  lib,
  nixpkgs,
}: let
  inherit (builtins) intersectAttrs isBool isString removeAttrs;
  inherit
    (lib)
    concatStringsSep
    filterAttrs
    filter
    splitString
    unique
    mapAttrs
    mapAttrsToList
    optional
    optionalAttrs
    zipAttrsWith
    concatLists
    ;

  # A UUID becomes one path component of the device, so a slash would escape /dev/disk/by-uuid and a
  # space would reach mount as two arguments. mkfs prints hex with optional dashes (BBD9-580F, or a
  # btrfs UUID with dashes), which is what this admits.
  uuidShape = "[A-Za-z0-9][A-Za-z0-9-]*";

  # The device a partition names: its UUID when the drive carries one, otherwise its label. This is
  # the path only -- mountsFromRecipe validates the UUID shape and refuses a partition that names
  # neither, naming the partition in the message.
  deviceOf = p:
    if p.uuid or "" != ""
    then "/dev/disk/by-uuid/${p.uuid}"
    else "/dev/disk/by-label/${p.label or ""}";

  merge = defaults: entry: let
    all = defaults // entry;
    extras = (defaults.extraOptions or []) ++ (entry.extraOptions or []);
  in
    removeAttrs all ["subvol" "options" "extraOptions"]
    // {
      options = unique ((all.options or [])
        ++ optional (isString (all.subvol or null)) "subvol=${all.subvol}"
        ++ extras);
    };

  # systemd.unit(5) escaping, taken from nixpkgs' own utils: '/' -> '-', every character
  # outside [A-Za-z0-9:_.] (including '-') -> "\xNN". fsLib is not a module, so the module
  # argset's `utils` is not in scope here; config/pkgs are unused by this function.
  # A path systemd cannot represent (e.g. "/mnt/../x") throws instead of writing a unit that
  # fails at boot -- the old slash-swap silently produced `mnt-..-x`.
  inherit
    (import (nixpkgs + /nixos/lib/utils.nix) {
      inherit lib;
      config = {};
      pkgs = {};
    })
    escapeSystemdPath
    ;

  unitName = escapeSystemdPath;
in {
  # -> attrset for `fileSystems`. An empty option list is dropped so NixOS defaults apply.
  mkMounts = defaults:
    mapAttrs (
      _: entry: let
        m = merge defaults entry;
      in
        if m.options == []
        then removeAttrs m ["options"]
        else m
    );

  # -> attrset for `fileSystems`, read from a host's terraform.json recipe (ADR-62773e12d275).
  # The recipe is the layout terraform.sh reproduces, so the partition mounts come from it instead
  # of being hand-written beside it: the mount point is the key, the label names the device, `fs`
  # is the fsType, and its comma list is the option list — `""` means the kernel's defaults, so an
  # empty option list is dropped the way mkMounts drops it.
  #
  # A partition may declare `uuid`, the filesystem UUID the drive carries. When it does, that names
  # the device instead of the label: a label is unique only within one drive, so a second drive or
  # another install writing the same label answers the same name, while a UUID names one filesystem.
  # The label stays declared either way, because mkfs writes it and terraform.sh checks against it.
  #
  # A partition with no `mount` is skipped: terraform.sh creates it and NixOS never mounts it.
  # Everything else that loses a mount quietly is refused. An entry with a mount and no label has
  # no device to name (`--emit` omits the label when the filesystem carries none), and two entries
  # claiming one mount point would keep only the last, since listToAttrs and `//` both drop the
  # A partition may declare `subvolumes`, the tree terraform.sh creates inside its filesystem. Each
  # declaration is a mount of that same device, fsType and options plus `subvol=<name>`, keyed by the
  # path the host reads it at; the one mounted at / replaces the partition's own mount, because the
  # host reads / from subvol=@ and not from the filesystem root. `boot: true` marks a mount systemd
  # has to bring up before the root filesystem switch. The shapes are refused here the way
  # terraform.sh refuses them at run: a subvolume mount that names nothing is a host booting into a
  # filesystem nobody created.
  mountsFromRecipe = recipe: let
    wanted = filter (p: (p.mount or "") != "") (recipe.partitions or []);

    # The option list a partition declares: a comma list, where "" means the kernel's defaults.
    opts = p: filter (o: o != "") (splitString "," (p.options or ""));

    entry = p: let
      uuid = p.uuid or "";
      options = opts p;
    in
      if uuid != "" && builtins.match uuidShape uuid == null
      then throw "terraform recipe: partition ${p.name or p.mount} declares \"${uuid}\", which is not a filesystem UUID"
      else if uuid == "" && p.label or "" == ""
      then throw "terraform recipe: partition ${p.name or p.mount} mounts ${p.mount} and has no label, so no device to name"
      else if p.fs or "" == ""
      then throw "terraform recipe: partition ${p.name or p.mount} mounts ${p.mount} and has no filesystem"
      else
        {
          device = deviceOf p;
          fsType = p.fs;
        }
        // optionalAttrs (options != []) {inherit options;};

    # What one partition contributes to fileSystems: its own mount, or, when it declares a tree, one
    # mount per subvolume of it. merge is the house sugar mkMounts wraps: `subvol=` lands after the
    # partition's own options, is never repeated, and the `subvol` attribute itself is dropped, since
    # NixOS mounts by the option, not by an attribute. A tree mount always has that option, so the
    # empty-option drop mkMounts does is not needed here.
    mountsOf = p:
      if p.subvolumes or [] == []
      then [
        {
          name = p.mount;
          value = entry p;
        }
      ]
      else
        map
        (s: {
          name = s.mount;
          value =
            merge (entry p) {subvol = s.name;} // optionalAttrs (s.boot or false) {neededForBoot = true;};
        })
        p.subvolumes;

    # A declared tree is refused rather than quietly mounted: only the btrfs partition mounting / can
    # carry one, it has to carry @ at /, and a name is a directory component while a mount is a path
    # the host reads, and neither may hold a space: terraform.sh keeps a tree as one space-separated
    # list, so a space would split an entry apart.
    complaint = p: let
      subs = p.subvolumes or [];
      root = lib.findFirst (s: s.mount == "/") null subs;
      badShape =
        filter
        (s:
          s.name or ""
          == ""
          || builtins.match "^@?[A-Za-z0-9._-]*$" (s.name or "") == null
          || builtins.match "^/[A-Za-z0-9._/-]*$" (s.mount or "") == null
          || ((s.mount or "") != "/" && lib.hasSuffix "/" (s.mount or ""))
          || lib.hasInfix ".." (s.mount or "")
          || !isBool (s.boot or false))
        subs;
    in
      if subs == []
      then []
      else if p.fs or "" != "btrfs" || p.mount or "" != "/"
      then ["partition ${p.name or p.mount} declares subvolumes and is not the btrfs partition mounting /"]
      else if builtins.length (filter (s: s.name == "@") subs) != 1
      then ["partition ${p.name or p.mount} declares a tree that does not carry @"]
      else if root == null || root.name != "@"
      then ["partition ${p.name or p.mount} declares a tree whose @ is not mounted at /"]
      else if badShape != []
      then ["partition ${p.name or p.mount} declares a subvolume name or path that is not a name and an absolute path"]
      else if filter (o: lib.hasPrefix "subvol=" o) (opts p) != []
      then ["partition ${p.name or p.mount} declares subvol= beside a subvolume tree, and mount keeps only one"]
      else if builtins.length subs != builtins.length (unique (map (s: s.name) subs))
      then ["partition ${p.name or p.mount} declares the same subvolume twice"]
      else [];

    complaints = concatLists (map complaint (recipe.partitions or []));
    mounts = concatLists (map mountsOf wanted);
    doubled =
      filter (m: builtins.length (filter (e: e.name == m) mounts) > 1) (unique (map (e: e.name) mounts));
  in
    if complaints != []
    then throw "terraform recipe: ${concatStringsSep "; " complaints}"
    else if doubled != []
    then throw "terraform recipe: ${concatStringsSep ", " doubled} is claimed more than once"
    else builtins.listToAttrs mounts;

  # -> { mounts, automounts }, both LISTS (systemd derives unit names from `where`); combine
  # groups with `joinUnitMounts`, never `//`.
  #
  # Sugar, on top of `options`/`subvol`:
  #   "/mnt/x" = "dev";       shorthand for { what = "dev"; }
  #   automount = true;       emits the paired `.automount`; the mount requires/follows it
  #   skipIfMissing = true;   skips the mount and automount when `what` doesn't exist at
  #                           unit start (ConditionPathExists)
  #   (ponytail: checked once, so a device plugged in later needs a unit restart)
  #
  # The automount is only a lazy trigger, so it keeps just `description`, `wantedBy`,
  # `unitConfig` and `automountConfig`. Mount-side deps (`requires`, `after`, ...) must not
  # leak onto it: a `network-online.target` dependency there closes an ordering cycle
  # through `local-fs.target`.
  mkUnitMounts = defaults: units: let
    entries =
      mapAttrs (
        _: u: let
          m = merge defaults (
            if isString u
            then {what = u;}
            else u
          );
        in
          removeAttrs m ["skipIfMissing"]
          // optionalAttrs (m.skipIfMissing or false) {
            unitConfig = (m.unitConfig or {}) // {ConditionPathExists = m.what;};
          }
      )
      units;

    mount = where: m:
      removeAttrs m ["automount"]
      // {
        inherit where;
        description = m.description or "Mount for ${where}";
        options = concatStringsSep "," m.options;
      }
      // optionalAttrs (m.automount or false) (let
        dep = ["${unitName where}.automount"];
      in {
        requires = (m.requires or []) ++ dep;
        after = (m.after or []) ++ dep;
      });

    automount = where: m:
      intersectAttrs {
        unitConfig = null;
        automountConfig = null;
      }
      m
      // {
        inherit where;
        description = m.description or "Automount for ${where}";
        wantedBy = m.wantedBy or ["multi-user.target"];
      };
  in {
    mounts = mapAttrsToList mount entries;
    automounts = mapAttrsToList automount (filterAttrs (_: m: m.automount or false) entries);
  };

  # [ mkUnitMounts result ] -> `{ mounts, automounts }`, ready to assign to `systemd`.
  joinUnitMounts = zipAttrsWith (_: concatLists);

  # Exported so a consumer names a unit exactly the way mkUnitMounts does.
  inherit unitName;

  # Exported so a consumer names a partition's device exactly the way mountsFromRecipe does.
  inherit deviceOf;
}
