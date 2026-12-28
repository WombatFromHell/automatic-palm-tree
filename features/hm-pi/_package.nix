{
  pkgs,
  tackPins,
  pinnedAssetPlatform,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release asset, so the version is
  # the tag `tack update pi` discovered and sha256 is the hash of the tarball it fetched.
  pin = tackPins._meta.pi;
in
  # Pi-Bolt ships a self-contained runtime tree. Keep that tree in libexec so the binary resolves
  # its resources beside itself; the bin entries are symlinks into that tree.
  pkgs.callPackage ../../modules/packages/pinned-release.nix {
    inherit pin;
    src = tackPins.pi;
    pname = "pi-bolt";
    binary = "$src/pi";
    mainProgram = "pi";
    description = "Pi-Bolt — a pinned Pi coding-agent release";
    homepage = "https://github.com/opensec-git/Pi-Bolt";
    license = pkgs.lib.licenses.mit;
    systems = [pinnedAssetPlatform];
    extraInstall = ''
      mkdir -p $out/libexec/pi-bolt
      cp -a "$src/." $out/libexec/pi-bolt/
      chmod -R u+rwX $out/libexec/pi-bolt
      rm -rf $out/libexec/pi-bolt/docs
      rm -rf $out/libexec/pi-bolt/assets
      rm -rf $out/libexec/pi-bolt/examples
      mv $out/bin/pi $out/libexec/pi-bolt/pi.bin
      # Do not patchelf this Bun executable: its loadable sections are not compatible with
      # patchelf. Invoke the unmodified binary through Nix's loader instead.
      printf '%s\n' \
        '#!${pkgs.bash}/bin/bash' \
        "exec ${pkgs.stdenv.cc.bintools.dynamicLinker} --library-path ${pkgs.glibc}/lib $out/libexec/pi-bolt/pi.bin \"\$@\"" \
        > $out/libexec/pi-bolt/pi
      chmod +x $out/libexec/pi-bolt/pi
      ln -s ../libexec/pi-bolt/pi $out/bin/pi
      ln -s ../libexec/pi-bolt/pi-start $out/bin/pi-start
    '';
  }
