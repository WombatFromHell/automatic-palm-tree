{
  stdenv,
  lib,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json. The tag template discovers the
  # release, so `tack update ghostty` moves it (metadata.json's strategy "semver" said the same).
  pin = tackPins._meta.ghostty;

  inherit (pin) version;

in
  # Ghostty upstream ships no binary release, so this takes the pkgforge AppImage
  # instead of nixpkgs' `ghostty`, which builds from source with zig. The AppImage's
  # payload is a self-contained AppDir: the launcher (bin/ghostty), the app
  # (shared/bin/ghostty), every shared library it needs, and the resource trees
  # (share/ghostty, share/terminfo, share/glib-2.0/schemas, share/bat,
  # share/systemd/user, share/dbus-1/services). Extracted into the store it keeps
  # working unpatched — the launcher is statically linked and derives its AppDir from
  # /proc/self/exe, exporting SHARUN_DIR, XDG_DATA_DIRS, TERMINFO, GSETTINGS_SCHEMA_DIR,
  # TEXTDOMAINDIR and the GL/driver search paths relative to it. So there is nothing to
  # patchelf and nothing to makeWrapper here; GPU drivers come from the nixGL wrapper
  # the home module applies (see ./home.nix).
  # shortcut: the AppDir's bundled libs have build-time paths rewritten to /tmp/EKFs=
  # (X11 locale, iso-codes, a bundled fontconfig conf dir). None is reachable here and
  # the launcher's own env covers locales, schemas and fonts; upgrade if UI translation
  # or a bundled font ever has to resolve. tests/appdir.nix holds the boundary: it plants
  # those four carriers and fails if any other path in the shipped tree carries one.
  stdenv.mkDerivation (finalAttrs: {
    pname = "ghostty-bin";
    inherit version;

    # The AppImage is the raw download: tack keeps it as one file, which is what the unpack below
    # needs to copy and extract.
    src = tackPins.ghostty;

    phases = ["unpackPhase" "installPhase"];

    # The AppImage runtime refuses to run from a read-only store path, so unpack a
    # writable copy of it. `--appimage-extract` writes the AppDir into $PWD.
    unpackPhase = ''
      cp "$src" ghostty.AppImage
      chmod +x ghostty.AppImage
      ./ghostty.AppImage --appimage-extract
    '';

    installPhase = ''
      mkdir -p $out
      cp -a squashfs-root/. $out/

      # AppImage scaffolding: the runtime entry points and hooks are only how the
      # .AppImage bootstraps itself, and the store already has bin/ghostty.
      rm -f $out/AppRun $out/AppRun.sh $out/AppRun.lib $out/dash $out/sharun \
        $out/.env $out/.DirIcon $out/bin/*.hook

      # The AppDir keeps its desktop entry and icon at the root; the store wants them
      # where the desktop search paths look.
      mkdir -p $out/share/applications $out/share/icons/hicolor/128x128/apps
      mv "$out/com.mitchellh.ghostty.desktop" "$out/share/applications/"
      mv "$out/com.mitchellh.ghostty.png" "$out/share/icons/hicolor/128x128/apps/com.mitchellh.ghostty.png"
    '';

    meta = with lib; {
      description = "Fast, native, feature-rich terminal emulator pushing modern features";
      longDescription = ''
        Ghostty upstream ships no binary release for Linux. This is the pkgforge
        AppImage for Ghostty, unpacked into the store rather than built from source.
      '';
      homepage = "https://ghostty.org/";
      downloadPage = "https://github.com/pkgforge-dev/ghostty-appimage";
      changelog = "https://ghostty.org/docs/install/release-notes/${builtins.replaceStrings ["."] ["-"] finalAttrs.version}";
      license = licenses.mit;
      mainProgram = "ghostty";
      # The pinned asset is the x86_64 AppImage, the only system this flake's hosts run.
      platforms = ["x86_64-linux"];
    };
  })
