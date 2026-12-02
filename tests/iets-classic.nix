# Build-tier guard for features/hm-iets/_classic.nix. The eval gate cannot see what a derivation
# puts in $out, and the layout IS the feature: iets finds the real Nix by reading
# `share/iets/real-nix-bin` beside the bin/ directory it was invoked from, walking symlink hops.
# So this builds the farm over a stub nix and a stub iets and asserts what a PATH entry looks like.
# Nothing is fetched -- both "binaries" are text this file writes.
let
  s = import ./support.nix;
  inherit (s) pkgs;

  # The real Nix, as the farm sees it: a bin/ of ordinary tools. `nix-store` is the one the farm
  # must NOT shadow — iets falls back to the nix beside the first nix-store on PATH when there is
  # no marker, so shadowing it would send the fallback back into iets.
  stubNix = pkgs.runCommand "stub-nix" {} ''
    mkdir -p $out/bin
    for t in nix nix-build nix-instantiate nix-shell nix-env nix-store nixos-rebuild; do
      # `$t` unbraced: a `$` before `{}` here would be interpolated by Nix, not by the shell.
      printf '#!/bin/sh\necho stub\n' > "$out/bin/$t"
      chmod +x "$out/bin/$t"
    done
  '';

  # Something named `iets`, which is what farm_real_dir refuses to exec as the real nix, plus the
  # meta.platforms the farm copies onto itself -- the pinned iets always has one, so this stub must.
  stubIets = pkgs.runCommand "iets" {meta.platforms = ["x86_64-linux"];} ''
    mkdir -p $out/bin
    printf '#!/bin/sh\necho stub\n' > $out/bin/iets
    chmod +x $out/bin/iets
  '';

  farm = pkgs.callPackage ../features/hm-iets/_classic.nix {
    nix = stubNix;
    iets = stubIets;
  };
in
  pkgs.runCommand "iets-classic-layout" {} ''
    set -e
    # Interpolated, not a shell variable: `$farm` is nothing's to set, and `dependsOn` is not a
    # derivation attribute -- naming the path here makes the farm an input of this build.
    farm="${farm}"

    # Every real tool stays reachable, and the four classic names point at iets instead.
    for t in ${stubNix}/bin/*; do
      # basename, not a bash parameter expansion: a `$` before `{}` inside a Nix string interpolates.
      name="$(basename "$t")"
      test -x "$farm/bin/$name"
    done
    # Named here, not read off farm.shadowed: the fixture must fail if the farm shadows a
    # different set, whatever the derivation claims.
    for name in nix nix-build nix-shell nix-instantiate; do
      test "$(readlink "$farm/bin/$name")" = "${stubIets}/bin/iets"
    done

    # Everything else keeps the real target: `nix-store` is how iets finds nix without a marker.
    test "$(readlink "$farm/bin/nix-store")" = "${stubNix}/bin/nix-store"
    test "$(readlink "$farm/bin/nixos-rebuild")" = "${stubNix}/bin/nixos-rebuild"

    # The marker sits beside bin/, which is where iets looks: dir/../share/iets/real-nix-bin
    # relative to the PATH entry. It names the real Nix's bin dir, trimmed on read.
    test -e "$farm/bin/../share/iets/real-nix-bin"
    test "$(cat "$farm/share/iets/real-nix-bin")" = "${stubNix}/bin"

    # NixOS's system path and Home Manager's generation are symlink farms over this one, so the
    # marker is reached through a hop: one link away, the marker is beside the hop's directory.
    hop="$TMPDIR/sys-bin"
    mkdir -p "$hop"
    ln -s "$farm/bin/nix" "$hop/nix"
    marker="$(dirname "$(readlink "$hop/nix")")/../share/iets/real-nix-bin"
    test "$(cat "$marker")" = "${stubNix}/bin"

    mkdir -p $out
  ''
