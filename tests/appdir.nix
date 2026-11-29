# Build-tier guard for features/hm-ghostty/_package.nix. The eval gate cannot see what a
# derivation puts in its $out, so this re-runs the derivation's *real* installPhase against a
# synthetic AppDir: the AppImage runtime is never executed, only the tree it would extract
# (`squashfs-root/`). The assertions are the store-layout contract the desktop environment and
# Home Manager read — bin/ghostty kept and executable, AppImage scaffolding dropped, the desktop
# entry and icon moved into share/, the resource trees left alone, and upstream's `/tmp/EKFs=`
# rewrite confined to the four bundled paths that actually carry it.
#
# Gated by tests/run.sh on the build's exit status, not on an evaluated value.
let
  s = import ./support.nix;
  inherit (s) pkgs lib;

  # `src` is never read: unpackPhase below is replaced, so a placeholder keeps the derivation
  # honest without fetching the ~140MB AppImage.
  placeholderSrc = pkgs.writeTextDir "ghostty.AppImage" "";

  # The AppImage runtime's own entry points and hooks, which installPhase deletes — planted here,
  # asserted absent there, from one list.
  scaffolds = ["AppRun" "AppRun.sh" "AppRun.lib" "dash" "sharun" ".env" ".DirIcon"];

  # Upstream's AppDir rewrite: four bundled paths carry a build-time `/tmp/EKFs=` placeholder
  # (an X11 locale dir, iso-codes, a fontconfig conf dir) - measured on the substituted real
  # payload. None is reachable here and the launcher's own env covers locales, schemas and fonts
  # (features/hm-ghostty/_package.nix's shortcut). They are planted here so the carrier assertion
  # below is about the shipped tree rather than about an empty fixture.
  ekfsCarriers = [
    "lib/libfontconfig.so.1.17.0"
    "lib/libglycin_ng.so"
    "lib/libgtk-4.so.1.2400.1"
    "shared/bin/ghostty"
  ];
  plantEkfs =
    lib.concatMapStringsSep "\n"
    (f: ''      printf '/tmp/EKFs=/usr/share/X11/locale
      ' > squashfs-root/${f}'')
    ekfsCarriers;

  # Resource trees the launcher resolves from its own AppDir, each with one file planted inside it.
  # The fixture plants them and the assertions read that file, so the tree list is written once and
  # a pruned tree fails rather than passing on an empty directory.
  trees = {
    "share/ghostty" = "expand.spec";
    "share/terminfo/g" = "ghostty";
    "share/glib-2.0/schemas" = "com.mitchellh.ghostty.gschema.xml";
    "share/bat/syntaxes" = "ghostty.sublime-syntax";
    "share/dbus-1/services" = "com.mitchellh.ghostty.service";
    "share/systemd/user" = "app-com.mitchellh.ghostty.service";
  };
  plantTrees =
    lib.concatMapStringsSep "\n"
    (t: ''
      mkdir -p squashfs-root/${t}
      touch squashfs-root/${t}/${trees.${t}}
    '')
    (lib.attrNames trees);

  # callPackage finds tackPins through support.nix's overlay, exactly as it does in production
  # where lib/default.nix injects it into the package set — so the derivation needs no argument.
  extracted =
    (pkgs.callPackage ../features/hm-ghostty/_package.nix {}).overrideAttrs
    (_final: _prev: {
      src = placeholderSrc;
      unpackPhase = ''
        mkdir -p squashfs-root/bin
        printf '#!/bin/sh\n' > squashfs-root/bin/ghostty
        chmod +x squashfs-root/bin/ghostty

        touch ${lib.concatStringsSep " " (map (t: "squashfs-root/${t}") scaffolds)} \
          squashfs-root/bin/ghostty.hook squashfs-root/bin/sharun.hook

        # The desktop entry and icon sit at the AppDir root, not under share/.
        printf '[Desktop Entry]\nType=Application\nName=Ghostty\nExec=ghostty\n' \
          > squashfs-root/com.mitchellh.ghostty.desktop
        printf 'png' > squashfs-root/com.mitchellh.ghostty.png

        # Upstream's bundled libs and launcher carry the rewritten build-time paths; the AppImage
        # runtime, which installPhase deletes, carries one too - so a changed rm list shows up as
        # a carrier rather than passing quietly.
        mkdir -p squashfs-root/lib squashfs-root/shared/bin
        ${plantEkfs}
        printf '/tmp/EKFs=/usr/share/iso-codes\n' > squashfs-root/AppRun

        # Resource trees the launcher resolves from its own AppDir; none is relocated.
        ${plantTrees}
      '';
    });
in
  pkgs.runCommand "ghostty-appdir-layout" {dependsOn = [extracted];} ''
    set -e
    P=${extracted}

    test -x "$P/bin/ghostty"
    test ! -e "$P/bin/ghostty.hook"
    test ! -e "$P/bin/sharun.hook"

    test -e "$P/share/applications/com.mitchellh.ghostty.desktop"
    test -e "$P/share/icons/hicolor/128x128/apps/com.mitchellh.ghostty.png"
    # Moved, not copied: the AppDir root must not keep a shadow copy the launcher could pick up.
    test ! -e "$P/com.mitchellh.ghostty.desktop"
    test ! -e "$P/com.mitchellh.ghostty.png"

    for scaffold in ${lib.concatStringsSep " " scaffolds}; do
      test ! -e "$P/$scaffold"
    done

    ${lib.concatMapStringsSep "\n" (t: ''test -e "$P/${t}/${trees.${t}}"'') (lib.attrNames trees)}

    # Only the planted upstream carriers may hold the placeholder. A file this build writes itself
    # (the launcher, the moved desktop entry, a resource tree) gaining a rewritten path, or
    # scaffolding surviving with one, fails here instead of at runtime on the host.
    carriers=$(grep -rl 'EKFs' "$P" | sed "s|^$P/||" | sort)
    test "$carriers" = "$(printf '%s\n' ${lib.concatStringsSep " " ekfsCarriers} | sort)"

    mkdir -p $out
  ''
