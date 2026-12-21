# Build-tier guard for features/hm-dsh/_package.nix. The eval gate cannot see what a derivation
# puts in its $out, so this re-runs the derivation's *real* installPhase against a synthetic
# AppDir: the pinned tarball is never fetched (src is a placeholder, and verifyPhase is dropped
# from the phase list so the placeholder never reaches the checksum gate). The assertions are the
# store-layout contract the desktop environment reads: the launcher wrapper, the desktop entry's
# keys, the icon copied -- not moved -- from the AppDir's own resources/, and the relative CLI
# symlink.
#
# Gated by tests/run.sh on the build's exit status, not on an evaluated value.
let
  s = import ./support.nix;
  inherit (s) pkgs lib featurePackage;

  # `src` is never read: unpackPhase below is replaced, so a placeholder keeps the derivation
  # honest without fetching the 431 MB asset.
  placeholderSrc = pkgs.writeTextDir "dsh.tar.gz" "";

  extracted =
    (featurePackage "dsh").overrideAttrs
    (_final: _prev: {
      src = placeholderSrc;
      # verifyPhase checks the real asset against the release manifest; the fixture's src is a
      # placeholder, so the gate is dropped and only unpack and install run.
      phases = ["unpackPhase" "installPhase"];
      unpackPhase = ''
        mkdir -p resources
        printf '#!/bin/sh\n' > deepseek-harness
        chmod +x deepseek-harness
        printf 'png' > resources/icon.png
        mkdir -p resources/runtime/cli/bin
        printf '#!/bin/sh\n' > resources/runtime/cli/bin/dsh
        # installPhase patches resources/app.asar (the window-all-closed fix), so the synthetic
        # AppDir carries the smallest asar that patch accepts: one packed lib/main.js with the
        # anchor exactly once. Layout per patch_asar.py's docstring.
        python3 - <<'PY'
        import json, struct
        content = b'if (quitting || shellInstallerOwnsQuit || sessionEnding) return;'
        header = {"files": {"lib": {"files": {"main.js": {"size": len(content), "offset": "0"}}}}}
        body = json.dumps(header, separators=(",", ":")).encode()
        pad = (-len(body)) % 4
        payload = struct.pack("<II", 4 + len(body) + pad, len(body)) + body + b"\0" * pad
        open("resources/app.asar", "wb").write(struct.pack("<II", 4, len(payload)) + payload + content)
        PY
      '';
    });
in
  pkgs.runCommand "dsh-appdir-layout" {dependsOn = [extracted];} ''
    set -e
    P=${extracted}

    test -x "$P/deepseek-harness"
    test -x "$P/bin/deepseek-harness"

    entry=$P/share/applications/deepseek-harness.desktop
    test -e "$entry"
    grep -qx 'Type=Application' "$entry"
    grep -qx 'Exec=deepseek-harness %U' "$entry"
    grep -qx 'Icon=deepseek-harness' "$entry"
    grep -qx 'StartupWMClass=dsh-desktop' "$entry"
    grep -qx 'MimeType=x-scheme-handler/dsh;' "$entry"

    icon=$P/share/icons/hicolor/512x512/apps/deepseek-harness.png
    test -e "$icon"
    # Copied, not moved: the AppDir keeps its own icon for Electron's runtime use, and the two
    # are byte-identical.
    test -e "$P/resources/icon.png"
    cmp "$P/resources/icon.png" "$icon"

    # The CLI link is relative and resolves inside $out to the bundled launcher; the fixture has
    # no Electron binary, so the assertion is the link, not an exec.
    test -L "$P/bin/dsh"
    test "$(readlink "$P/bin/dsh")" = "../resources/runtime/cli/bin/dsh"
    test -e "$P/bin/../resources/runtime/cli/bin/dsh"

    mkdir -p $out
  ''
