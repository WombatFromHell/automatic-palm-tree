# Build-tier guard for features/hm-brave/_package.nix. What a derivation puts in $out is not an
# evaluated value, so this re-runs the derivation's *real* unpackPhase and installPhase over a
# synthetic .deb assembled by tar + ar: nothing is compiled and no browser is fetched. The
# binaries are copies of a store ELF (mode 755 via `install -m`, not the read-only 555 a plain cp
# of a store binary keeps), because patchelf refuses a text file -- that is the one thing the
# fixture cannot fake, and a patchelf failure fails the build itself rather than an assertion
# here. `brave-browser` is faked faithfully: the deb ships it as a #!/bin/bash script, and a
# script whose shebang still points at /bin/bash is a browser that will not start off NixOS.
# The GL/VA/gbm/EGL/Vulkan pins live in lib/graphics.nix and land on a symlinkJoin'd layer
# the feature home.nix composes around the package, so this fixture proves both layers: the
# package wrapper keeps only deb-specific needs (scrubbed xdg-utils, driverLink, flags), and
# the wrapped layer carries the five discovery pins into the same mesa the package rpath
# lists. The pins are --set, not --set-default (a stale pin inherited from an old generation
# must not outrank the new wrapper's), and the xdg-utils brave shells out to is a copy that
# unsets all five, so xdg-open children never inherit them (handoff review items 2 and 3).
# Declarative makeWrapper prefixes only, no --run script and no host library paths
# (features/hm-brave/NOTES.md).
#
# Gated by tests/run.sh on the build's exit status, not on an evaluated value.
let
  s = import ./support.nix;
  inherit (s) pkgs unstablePackage lib;

  # The production composition: hm-brave's home.nix wraps the package with the shared
  # helper, against the same unstable mesa the package builds with.
  graphicsWith = pkg:
    ((import ../lib/graphics.nix {inherit lib;}) {
      pkgs = pkgs.unstable;
      mesa = pkgs.unstable.mesa;
    }).wrap
    pkg;

  # A real store ELF: patchelf needs real ELF bytes, and every patched file has to be one. It
  # also has to *run* after patchelf replaces its rpath with the browser's library list, which
  # carries no gmp/readline -- coreutils `ls` dies with "libgmp.so.10 missing" once patched, so
  # the fixture app is `patch`, whose only libraries are the glibc the interpreter supplies and
  # libstdc++ that the declared rpath does include.
  elf = pkgs.gnupatch;

  # The deb payload unpackPhase and installPhase read, assembled the way dpkg-deb would: an ar
  # archive of debian-binary + control.tar.gz + data.tar.gz. Built by hand rather than with
  # `dpkg-deb -b` because the payload has to carry chrome-sandbox's *recorded* mode -- root-owned
  # setuid. A builder running as nixbld cannot put that bit on a file it created (the sandbox
  # refuses the chmod), so `tar --mode` records it in the header instead. Without that entry the
  # fixture cannot reproduce the thing that broke: `dpkg-deb -x` preserves modes and dies on the
  # chmod, exactly as Brave's real deb does.
  deb =
    pkgs.runCommand "brave-deb-fixture" {
      nativeBuildInputs = [pkgs.dpkg pkgs.binutils pkgs.gzip];
    } ''
      mkdir -p payload/opt/brave.com/brave payload/usr/share/applications DEBIAN

      for b in brave chrome_crashpad_handler libbrave.so.1; do
        install -m755 ${elf}/bin/patch payload/opt/brave.com/brave/$b
      done
      install -m755 ${elf}/bin/patch payload/opt/brave.com/brave/chrome-sandbox

      printf '#!/bin/bash\nHERE="$(dirname "$0")"\nexec "$HERE/brave" "$@"\n' \
        > payload/opt/brave.com/brave/brave-browser
      chmod 755 payload/opt/brave.com/brave/brave-browser
      printf 'png' > payload/opt/brave.com/brave/product_logo_128.png

      for d in com.brave.Browser brave-browser; do
        printf '[Desktop Entry]\nType=Application\nName=Brave\nExec=/usr/bin/brave-browser-stable\n' \
          > payload/usr/share/applications/$d.desktop
      done

      printf 'Package: brave-browser\nVersion: 0\nArchitecture: amd64\n' > DEBIAN/control

      # chrome-sandbox ships root-owned setuid. tar's --mode is global, so every entry is recorded
      # that way -- stricter than the real deb, and any extraction that preserves modes fails on it.
      tar --mode=4755 --owner=root --group=root --numeric-owner -cf data.tar -C payload .
      gzip -n data.tar
      tar -cf control.tar -C DEBIAN .
      gzip -n control.tar
      printf '2.0\n' > debian-binary
      ar -rcD "brave-browser_0_amd64.deb" debian-binary control.tar.gz data.tar.gz

      cp "brave-browser_0_amd64.deb" "$out"
    '';

  # The derivation under test, with the pinned download swapped for the fixture payload.
  underTest = args:
    (unstablePackage "brave" args).overrideAttrs
    # verifyPhase is dropped: the fixture deb is synthetic, so no vendored checksum describes it.
    # This suite proves unpack+install layout; the checksum proof is tests/brave-verify.bats.
    (_final: _prev: {
      src = deb;
      phases = ["unpackPhase" "installPhase"];
    });

  plain = underTest {};
  # The feature-composed layer: the package wrapped by lib/graphics.nix, as production wires it.
  wrapped = graphicsWith plain;
  # Flags arrive from programs.chromium's override as one string. The `$(id)` and the quote are
  # the injection: substituted unescaped they execute at build time.
  flagged = underTest {commandLineArgs = "--password-store=basic --flag=$(id) --quote=\"x\"";};
in
  pkgs.runCommand "brave-store-layout" {
    dependsOn = [plain flagged wrapped];
    nativeBuildInputs = [pkgs.patchelf];
  } ''
    set -e
    P=${plain}
    G=${wrapped}
    W=${flagged}

    # The app lives under opt/. bin/ entries are wrappers, not symlinks: they carry the GL
    # driver path, xdg-utils on PATH and the flags Home Manager overrides the package with.
    test -x "$P/opt/brave.com/brave/brave"
    test -x "$P/bin/brave"
    test ! -L "$P/bin/brave"
    test -x "$P/bin/brave-browser"
    test ! -L "$P/bin/brave-browser"
    grep -qa "$P/opt/brave.com/brave/brave" "$P/bin/brave"
    grep -qa "$P/opt/brave.com/brave/brave-browser" "$P/bin/brave-browser"
    grep -qa xdg-utils-scrubbed "$P/bin/brave"
    # The GPU driver directory, which is what addDriverRunpath's setup hook hands the wrapper.
    grep -qa "${pkgs.addDriverRunpath.driverLink}/lib" "$P/bin/brave"
    # The package layer must NOT carry the discovery pins: they live once in lib/graphics.nix,
    # and a copy here would be a second definition to keep in sync (and a second mesa path).
    for w in "$P/bin/brave" "$P/bin/brave-browser"; do
      if grep -qaE 'LIBGL_DRIVERS_PATH|GBM_BACKENDS_PATH|LIBVA_DRIVERS_PATH|__EGL_VENDOR|VK_DRIVER_FILES' "$w"; then
        echo "GPU pins duplicated into the package wrapper: $w"
        exit 1
      fi
    done

    # The wrapped layer carries all five, as absolute paths into the same mesa the package
    # rpath lists. --set, not --set-default: after a flake bump, a long-lived process that
    # inherited stale pins from the old generation must not outrank the new wrapper's pins
    # (--set-default would let the stale value win; once that generation is GC'd the paths
    # dangle and EGL falls back to software). A user override means editing the wrapper.
    # Off NixOS, mesa's compile-time driver path (/run/opengl-driver) is absent, so discovery
    # is pinned here instead of falling through to host scan dirs (/etc/glvnd,
    # /usr/share/vulkan/icd.d). radeon_icd is AMD-only; the non-NixOS hosts are AMD-only.
    M=${pkgs.unstable.mesa}
    for w in "$G/bin/brave" "$G/bin/brave-browser"; do
      grep -qaE "LIBGL_DRIVERS_PATH=[^ ]*$M/lib/dri" "$w"
      grep -qaE "GBM_BACKENDS_PATH=[^ ]*$M/lib/gbm" "$w"
      grep -qaE "LIBVA_DRIVERS_PATH=[^ ]*$M/lib/dri" "$w"
      grep -qaE "__EGL_VENDOR_LIBRARY_FILENAMES=[^ ]*$M/share/glvnd/egl_vendor.d/50_mesa.json" "$w"
      grep -qaE "VK_DRIVER_FILES=[^ ]*$M/share/vulkan/icd.d/radeon_icd.x86_64.json" "$w"
    done
    # The --set-default form (VAR falls back to an inherited value) would let a stale value win.
    for w in "$G/bin/brave" "$G/bin/brave-browser"; do
      for v in LIBGL_DRIVERS_PATH GBM_BACKENDS_PATH LIBVA_DRIVERS_PATH __EGL_VENDOR_LIBRARY_FILENAMES VK_DRIVER_FILES; do
        if grep -qF "''${v}=\''${{v}-" "$w"; then
          echo "--set-default (stale-inheritable) form for $v in $w"
          exit 1
        fi
      done
    done

    # The xdg-open scrub: brave's PATH prefix points at a copy of xdg-utils whose wrapper
    # unsets all five discovery pins, so xdg-open children never inherit them.
    X=${plain.passthru.xdgUtilsScrubbed}
    for v in LIBGL_DRIVERS_PATH GBM_BACKENDS_PATH LIBVA_DRIVERS_PATH __EGL_VENDOR_LIBRARY_FILENAMES VK_DRIVER_FILES; do
      grep -qa "unset $v" "$X/bin/xdg-open"
    done

    # Behavioral, not just text: the scrub strips the var from xdg-open's children. xdg-open's
    # generic mode honors $BROWSER and, with no default https handler in the sandbox, falls
    # through to it; plain xdg-open would pass VK_DRIVER_FILES through, the scrubbed copy must not.
    DUMP=$PWD/dump.sh
    printf '#!${pkgs.stdenv.shell}\necho "[''${VK_DRIVER_FILES-ABSENT}]" > "$OUT"\n' > "$DUMP"
    chmod +x "$DUMP"
    rm -f "$PWD/leak.txt"
    OUT="$PWD/leak.txt" VK_DRIVER_FILES=x BROWSER="$DUMP" \
      "$X/bin/xdg-open" https://example.com >/dev/null 2>&1 || true
    got=$(cat "$PWD/leak.txt" 2>/dev/null || echo NOT-RAN)
    if [ "$got" != "[ABSENT]" ]; then
      echo "scrubbed xdg-open leaked VK_DRIVER_FILES to child: $got"
      exit 1
    fi
    # The layers compose: the outer wrapper execs the package's own wrapper, which execs the
    # fixture app (`patch`).
    "$G/bin/brave" --version | grep -q 'GNU patch'
    for w in "$P/bin/brave" "$P/bin/brave-browser" "$G/bin/brave" "$G/bin/brave-browser"; do
      if grep -qa -e '/usr/lib64' -e 'brave-host-va' "$w"; then
        echo "host GL/VA paths leaked into $w"
        exit 1
      fi
    done
    # The wrapper is compiled, so prove it runs: the fixture's app is `patch`.
    "$P/bin/brave" --version | grep -q 'GNU patch'

    # The setuid helper extracts without the suid bit: Chrome uses the namespace sandbox here, and
    # a non-root builder could not set the bit anyway.
    test -x "$P/opt/brave.com/brave/chrome-sandbox"
    test ! -u "$P/opt/brave.com/brave/chrome-sandbox"

    # Executables need the store interpreter too. chrome_crashpad_handler and chrome-sandbox
    # ship pointing at /lib64/ld-linux-x86-64.so.2, which is a host symlink, not a store path.
    for b in brave chrome_crashpad_handler chrome-sandbox; do
      interp=$(patchelf --print-interpreter "$P/opt/brave.com/brave/$b")
      case "$interp" in
      /nix/store/*) ;;
      *) echo "no store interpreter on $b: $interp"; exit 1 ;;
      esac
    done

    # The rpath is the library list the derivation declares, not the copied ELF's own.
    for f in "$P"/opt/brave.com/brave/*.so*; do
      rpath=$(patchelf --print-rpath "$f")
      case "$rpath" in
      *gtk+3*) ;;
      *) echo "rpath not rewritten on $(basename "$f"): $rpath"; exit 1 ;;
      esac
    done

    # The launcher's shebang has to point at a store bash: /bin/bash is a host symlink.
    head -1 "$P/opt/brave.com/brave/brave-browser" | grep -q '^#!\(/nix/store/\|/usr/bin/env /nix/store/\)'

    # Flags reach both entry points and stay verbatim: escaped into makeWrapper, not expanded
    # by the build shell.
    for w in "$W/bin/brave" "$W/bin/brave-browser"; do
      grep -qa -- '--password-store=basic' "$w"
      grep -qa -- '--flag=$(id)' "$w"
    done

    # Desktop entries move into share/ and lose the rpm's absolute Exec, which points at a
    # path nothing in the store has.
    test -e "$P/share/applications/com.brave.Browser.desktop"
    test -e "$P/share/applications/brave-browser.desktop"
    grep -q '^Exec=brave-browser$' "$P/share/applications/com.brave.Browser.desktop"
    grep -q '^Exec=brave-browser$' "$P/share/applications/brave-browser.desktop"
    grep -qv '/usr/bin/' "$P/share/applications/brave-browser.desktop"

    # The icon is installed where the desktop search paths look, and the deb's usr/ is gone.
    test -e "$P/share/icons/hicolor/128x128/apps/brave-browser.png"
    test ! -e "$P/usr"

    mkdir -p $out
  ''
