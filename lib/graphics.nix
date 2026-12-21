# Declarative GPU driver discovery for nixpkgs-built GUI apps on non-NixOS hosts: one
# definition of the five discovery pins, consumed by wrapping a package (lib/graphics.nix is
# a pure function, so suites import it directly and assert on the wrapper text).
#
# Contract: the wrapped package must already resolve nixpkgs' mesa/glvnd/vulkan-loader
# through its RUNPATH -- a nixpkgs-built app, or a deb patched at package level (hm-brave).
# This helper only redirects *discovery*; the five vars are absolute store paths, not
# search-path extensions, so no child process can pick up a nixpkgs library through them.
# LD_LIBRARY_PATH is the only var that extends library search, and nothing here sets it:
# off NixOS a driver env there would be inert anyway (the host's loader never reads it),
# and on NixOS /run/opengl-driver is the sanctioned path each app's own wrapper adds.
# Raw debs/AppImages need package-level patchelf first -- wrapping them alone points
# drivers at libs whose own deps die on empty RUNPATH (DT_RUNPATH is not transitive).
#
# `mesa` must be the same pin the app builds against (`pkgs.unstable.mesa` in this flake),
# or the drivers land against a different glibc than the loader expects.
#
# Exports: `vars` -- the five variable names; `wrap` -- the symlinkJoin'd wrapper below;
# `scrubbedXdgUtils` -- an xdg-utils copy whose wrappers --unset all five, for consumers
# that shell out to xdg-open through the wrapper's PATH prefix (hm-brave).
#
# ponytail: `wrap`'s exports inherit into xdg-open children; that is why scrubbedXdgUtils
# exists -- consumers put it on their wrapper PATH instead of xdg-utils. Terminals need a
# spawn-point scrub of their own before ghostty/zed take this wrap -- see
# .pi/HANDOFF-graphics-env-leak.md item 1.
{lib}: {
  pkgs,
  mesa,
}: let
  env = {
    LIBGL_DRIVERS_PATH = "${mesa}/lib/dri";
    GBM_BACKENDS_PATH = "${mesa}/lib/gbm";
    LIBVA_DRIVERS_PATH = "${mesa}/lib/dri";
    __EGL_VENDOR_LIBRARY_FILENAMES = "${mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
    # radeon_icd is AMD-only; the non-NixOS hosts are AMD-only (features/hm-brave/NOTES.md).
    VK_DRIVER_FILES = "${mesa}/share/vulkan/icd.d/radeon_icd.x86_64.json";
  };
  vars = lib.attrNames env;
  # --set, not --set-default: after a flake bump, a long-lived process that inherited the
  # old generation's pins must not outrank this wrapper's (--set-default lets the inherited
  # stale value win, and once that generation is GC'd the paths dangle into software
  # rendering). A user who wants an override edits the wrapper -- it is declarative here.
  # Note: --set/--unset overwrite; neither can restore a value a host profile had set for any
  # of the five (unlikely on Bazzite). That is an accepted edge, not a loss of host config.
  args = lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "--set ${k} ${lib.escapeShellArg v}") env);
  # xdg-open scrub: consumers that shell out to xdg-open through the wrapper's PATH prefix
  # put this copy on PATH instead of xdg-utils, so xdg-open children never inherit the pins
  # (handoff review item 3; the variable list is `vars`, the one definition above).
  scrubbedXdgUtils = pkgs.symlinkJoin {
    name = "xdg-utils-scrubbed";
    paths = [pkgs.xdg-utils];
    nativeBuildInputs = [pkgs.makeWrapper];
    postBuild = ''
      for f in $out/bin/*; do
        wrapProgram "$f" ${lib.concatMapStringsSep " " (v: "--unset ${v}") vars}
      done
    '';
  };
  wrap = pkg:
    pkgs.symlinkJoin (
      {
        name = "${pkg.name}-graphics";
        paths = [pkg];
        nativeBuildInputs = [pkgs.makeWrapper];
        postBuild = ''
          if [ -d "$out/bin" ]; then
            for f in "$out/bin"/*; do
              wrapProgram "$f" ${args}
            done
          fi
        '';
      }
      # The wrapper keeps the base's pname/version, so "a wrapped package keeps its identity"
      # suites (tests/wrap.nix) read the same name off the base and the wrapper.
      // lib.optionalAttrs (pkg ? pname) {
        inherit (pkg) pname;
        version = pkg.version or null;
      }
    );
in {
  inherit vars;
  inherit wrap;
  inherit scrubbedXdgUtils;
}
