{
  pkgs,
  tackPins,
  pinnedAssetPlatform,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset, so the version is
  # the tag `tack update pi` discovered and sha256 is the hash of the tarball it fetched. The pin is
  # named for the program this feature exposes; the asset it fetches is named `pig`.
  pin = tackPins._meta.pi;
in
  # Upstream ships a statically linked Go binary, so nothing here compiles and no interpreter is
  # rewritten: no patchelf, no rustPlatform, no bun tree. The tarball is one directory holding `pig`
  # beside LICENSE, NOTICE and THIRD_PARTY_NOTICES.md, and tack unpacks it under the pin's name, so
  # the executable sits at $src/pig. The copy, the stamp check and the pin-derived meta are
  # modules/packages/pinned-release.nix.
  #
  # `pig version` is the stamp that names this release (`pig: 0.9.0`). `pig --version` prints the Pi
  # version pig follows -- 1.7.0 for v0.9.0 -- so the helper is told which command to read.
  #
  # pig keeps its settings, auth and sessions in ~/.pig; Pi keeps them in ~/.pi. PIG_USE_PI_DIRS=1
  # moves pig onto Pi's layout, which is what a user typing `pi` expects, so bin/pi is a wrapper over
  # bin/pig carrying that variable. Both names stay on PATH: `pig` is the binary as upstream publishes
  # it, `pi` is the same binary on Pi's directories.
  pkgs.callPackage ../../modules/packages/pinned-release.nix {
    inherit pin;
    src = tackPins.pi;
    pname = "pig";
    binary = "$src/pig";
    mainProgram = "pig";
    versionArgs = "version";
    description = "PiG — a Go implementation of the Pi coding agent, exposing pi on Pi's directories";
    homepage = "https://github.com/MichaelKinsy/PiG";
    license = pkgs.lib.licenses.mit;
    systems = [pinnedAssetPlatform];
    # The licence and the third-party notices ship beside the binary, in the layout Home Manager and
    # nixpkgs read. printf, not a heredoc: the single-quoted format keeps `$@` literal while `%s`
    # takes the store path the builder resolves.
    extraInstall = ''
      mkdir -p $out/share/licenses/pig
      cp "$src/LICENSE" "$src/NOTICE" $out/share/licenses/pig/
      printf '#!/bin/sh\nexec env PIG_USE_PI_DIRS=1 "%s/bin/pig" "$@"\n' "$out" > "$out/bin/pi"
      chmod +x "$out/bin/pi"
    '';
    # pig reads its config directory even for --help, and the build sandbox has no writable one;
    # PIG_OFFLINE keeps startup from reaching for model catalogs the sandbox cannot serve. --help is
    # the observable proof of the wrapper: plain pig creates $HOME/.pig/agent, pig with
    # PIG_USE_PI_DIRS=1 creates $HOME/.pi/agent instead.
    extraCheck = ''
      export HOME="$TMPDIR"
      export PIG_OFFLINE=1
      "$out/bin/pi" --help >/dev/null
      test -d "$TMPDIR/.pi/agent"
      test ! -d "$TMPDIR/.pig/agent"
    '';
  }
