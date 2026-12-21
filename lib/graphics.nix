# Declarative GPU driver discovery for nixpkgs-built GUI apps, on any host: the vendor rows live
# in lib/gpu-vendors.nix, and this helper is the pure function that turns one row into wrapper
# arguments, so suites import it directly and assert on the arguments instead of restating pins.
#
# Contract: the wrapped package must already resolve nixpkgs' mesa/glvnd/vulkan-loader through its
# RUNPATH -- a nixpkgs-built app, or a deb patched at package level (hm-brave). This helper only
# redirects *discovery*; every pin is an absolute store path, so no child process can pick up a
# nixpkgs library through one. LD_LIBRARY_PATH is the only variable that extends library search,
# and nothing here sets it: off NixOS a driver env there would be inert anyway (the host's loader
# never reads it), and on NixOS /run/opengl-driver is the sanctioned path each app's own wrapper
# adds. Raw debs/AppImages need package-level patchelf first -- wrapping them alone points drivers
# at libraries whose own dependencies die on an empty RUNPATH (DT_RUNPATH is not transitive).
#
# `vendor` is required and has no default: a host declares it as the `gpuVendor` fact
# (lib/host-options.nix types it from the table's own names), so nothing can be wrapped unpinned
# or pinned to a vendor nobody declared. The mesa is read from the set the caller hands over, so
# the pins cannot name a mesa the package was not built against (pkgs.unstable in this flake).
#
# Exports: `env` -- the pins for this vendor; `vars` -- their names; `makeWrapperArgs` -- the same
# pins as wrapper arguments, for a package that builds its own wrapper (hm-brave);
# `scrubbedXdgUtils` -- an xdg-utils copy whose wrappers --unset *every* row's names, for
# consumers that shell out to xdg-open through the wrapper's PATH prefix.
#
# ponytail: `makeWrapperArgs`' exports inherit into xdg-open children; that is why
# scrubbedXdgUtils exists -- consumers put it on their wrapper PATH instead of xdg-utils. The
# scrub is vendor-blind (the union of every row), so a name one vendor sets and another does not
# cannot leak. A terminal or editor would need a spawn-point scrub of its own before taking these
# pins; ghostty/zed stay unwrapped instead (.pi/HANDOFF-graphics-env-leak.md item 1).
{lib}: {
  pkgs,
  vendor,
}: let
  rows = import ./gpu-vendors.nix {
    inherit (pkgs) mesa;
    intelMediaDriver = pkgs.intel-media-driver;
  };
  # Unreachable for a host (the enum is the table's names) but not for a direct caller, and a
  # vendor with no row must fail by name rather than wrap with an empty pin set.
  env = rows.${vendor} or (throw "gpuVendor \"${vendor}\" has no row in lib/gpu-vendors.nix: env-pin mode only serves mesa-backed vendors (see .pi/PLAN-gpu-integration.md Gate 0).");
  vars = lib.attrNames env;
  allVars = lib.unique (lib.concatMap lib.attrNames (lib.attrValues rows));
  # --set, not --set-default: after a flake bump, a long-lived process that inherited the old
  # generation's pins must not outrank this wrapper's (--set-default lets the inherited stale
  # value win, and once that generation is GC'd the paths dangle into software rendering). A user
  # who wants an override edits the wrapper -- it is declarative here. Neither form can restore a
  # value a host profile had set for any of these names (unlikely on Bazzite); accepted edge.
  makeWrapperArgs = lib.flatten (lib.mapAttrsToList (k: v: ["--set" k v]) env);
  scrubArgs = lib.concatMapStringsSep " " (v: "--unset ${v}") allVars;
  # xdg-open scrub: consumers that shell out to xdg-open through the wrapper's PATH prefix put
  # this copy on PATH instead of xdg-utils, so xdg-open children never inherit the pins.
  scrubbedXdgUtils = pkgs.symlinkJoin {
    name = "xdg-utils-scrubbed";
    paths = [pkgs.xdg-utils];
    nativeBuildInputs = [pkgs.makeWrapper];
    postBuild = ''
      for f in $out/bin/*; do
        wrapProgram "$f" ${scrubArgs}
      done
    '';
  };
in {
  inherit env vars makeWrapperArgs scrubbedXdgUtils;
}
