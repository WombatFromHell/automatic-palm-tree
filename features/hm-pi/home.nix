# 'pi': PiG, a Go implementation of the Pi coding agent, taken from the release asset .tack pins
# (see ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile → "hm-pi"), like
# every other feature — the feature list is the gate, no extra enable flag.
#
# Upstream publishes one executable, `pig`. ./_package.nix unpacks the pinned asset and adds
# `bin/pi`, a wrapper setting PIG_USE_PI_DIRS=1 so pig keeps its settings, auth and sessions in
# ~/.pi, the layout Pi uses. Both names stay on PATH: `pig` is the binary as upstream ships it.
#
# Nothing here installs into ~/.pi: the store tree is the installation, and `tack update pi` moves
# it. `home.packages` rather than a `programs.pi` option — Pi takes no declarative configuration
# here, so there is nothing to generate, and an option would only invent an interface.
{pkgs, ...}: let
  # Bound, not written inside the list literal: `[f x {}]` is a three-element list in Nix, not an
  # application.
  pig = pkgs.callPackage ./_package.nix {};
in {
  home.packages = [pig];
}
