# 'pi': Pi-Bolt, a pinned Pi coding-agent release, taken from the release asset .tack pins
# (see ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile → "hm-pi"), like
# every other feature — the feature list is the gate, no extra enable flag.
#
# Upstream publishes `pi` and `pi-start` beside their runtime resources. ./_package.nix keeps that
# tree in libexec and exposes both entry points through bin/pi and bin/pi-start.
#
# Nothing here installs into ~/.pi: the store tree is the installation, and `tack update pi` moves
# it. `home.packages` rather than a `programs.pi` option — Pi takes no declarative configuration
# here, so there is nothing to generate, and an option would only invent an interface.
{pkgs, ...}: let
  # Bound, not written inside the list literal: `[f x {}]` is a three-element list in Nix, not an
  # application.
  pi = pkgs.callPackage ./_package.nix {};
in {
  home.packages = [pi];
}
