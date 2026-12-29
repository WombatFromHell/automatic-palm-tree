# 'mitos': the Mitos editor (a Helix fork), taken from the release .deb asset .tack pins (see
# ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile → "hm-mitos"), like
# every other feature — the feature list is the gate, no extra enable flag.
#
# The binary goes on PATH through home.packages. Nothing is installed outside the store, so the
# pin is the only copy `ms` exists in — `tack update mitos` is what moves it. The three names
# (ms, mitos, hx) all wrap the one real binary, each carrying MITOS_RUNTIME at the runtime tree
# the deb ships, so the editor finds its grammars and queries however it is invoked.
{pkgs, ...}: let
  # Bound, not written inside the list literal: `[f x {}]` is a three-element list in Nix, not an
  # application.
  mitos = pkgs.callPackage ./_package.nix {};
in {
  home.packages = [mitos];
}
