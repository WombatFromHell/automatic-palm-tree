{
  lib,
  stdenv,
  patchelf,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json. The tag template is the channel
  # filter metadata.json carried: the repo also publishes android-v*/ios-v* releases, and
  # `bolt-v{version}` never matches those, so `tack update pibolt` moves only the desktop tags.
  pin = tackPins._meta.pibolt;
in
  # Upstream ships a prebuilt bun single-file executable, so nothing here compiles. The tarball is
  # one directory holding `pi`, `pi-start` and the resources `pi` resolves beside itself —
  # package.json (its version stamp: pi prints 0.0.0 when it cannot read it), theme/, assets/,
  # docs/ and native/*.node. The whole tree therefore goes to libexec/ together, and bin/ only
  # links into it.
  #
  # Upstream publishes SHA256SUMS plus a signature, not a per-asset `<asset>.sha256`, so there is no
  # sidecar pin to compare against here: the locked sha256 is the hash tack computed on its fetch.
  # shortcut: to verify against upstream's SHA256SUMS.sig, add checksum pins and a verifyPhase like
  # features/hm-brave's; upgrade when a release is ever tampered with.
  stdenv.mkDerivation (finalAttrs: {
    pname = "pi-bolt-bin";
    # pins.toml's tag pattern carries the channel prefix; the store path wants the version numbers
    # the tag names: pi-bolt-bin-v1.4.0, not pi-bolt-bin-bolt-v1.4.0.
    inherit (pin) version;

    # tack unpacks the locked tarball into a store dir whose name is the pin's, so there is no
    # unpackPhase here and no xz assumption to keep in sync with upstream.
    src = tackPins.pibolt;
    # An explicit phase list replaces stdenv's default one, so the install check below only runs
    # because it is named here.
    phases = ["installPhase" "installCheckPhase"];
    nativeBuildInputs = [patchelf];
    # Prebuilt binaries carry their own symbols and BuildID; strip has nothing to gain here.
    dontStrip = true;

    installPhase = ''
      runHook preInstall

      mkdir -p $out/bin $out/libexec
      cp -R "$src" $out/libexec/pi-bolt
      # The pin is an unpacked store path: its directories are 555 and cp -R keeps them, so both the
      # rm below and patchelf's rename over `pi` would fail on a read-only copy. The tree the old
      # fetchurl + tar unpack produced was writable, so this chmod is what the mv used to get free.
      chmod -R u+w "$out/libexec/pi-bolt"

      # docs/ and examples/ are upstream source-tree extras; pi resolves its resources (theme/,
      # assets/, native/) beside itself and never reads them.
      rm -rf "$out/libexec/pi-bolt/docs" "$out/libexec/pi-bolt/examples"
      # `pi` is dynamically linked against the host's glibc (/lib64); `pi-start` is statically
      # linked, so only pi needs rewriting into the store.
      linker="$(cat $NIX_CC/nix-support/dynamic-linker)"
      patchelf --set-interpreter "$linker" \
        --set-rpath "${lib.makeLibraryPath [stdenv.cc.libc]}" \
        "$out/libexec/pi-bolt/pi"

      ln -s ../libexec/pi-bolt/pi $out/bin/pi
      ln -s ../libexec/pi-bolt/pi-start $out/bin/pi-start

      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck

      # The rewritten interpreter is what makes a store-path binary run at all, and 0.0.0 is what
      # pi prints when package.json is not beside the executable it resolved.
      # pi opens a trust lock under $HOME at startup, and the build sandbox has no writable one.
      export HOME="$TMPDIR"
      ver="$($out/bin/pi --version)"
      case "$ver" in
        0.0.0*)
          echo "pi did not read package.json next to the binary: $ver" >&2
          exit 1
          ;;
      esac
      echo "$ver" | grep -q 'Pi-Bolt'
      $out/bin/pi-start --help | grep -q 'pi-bolt'

      runHook postInstallCheck
    '';

    meta = {
      description = "Pi-Bolt — the Pi coding agent as a prebuilt release binary, with bundled extensions and phone remote control";
      homepage = "https://github.com/opensec-git/Pi-Bolt";
      changelog = "https://github.com/opensec-git/Pi-Bolt/releases/tag/${pin.tag}";
      license = lib.licenses.mit;
      mainProgram = "pi";
      # The pinned asset is the linux-x64 release, the only system this flake's hosts run.
      platforms = ["x86_64-linux"];
    };
  })
