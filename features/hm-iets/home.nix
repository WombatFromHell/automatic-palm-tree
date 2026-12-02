# 'iets': the pinned evaluator (./_package.nix) plus the classic symlink farm that puts it on PATH
# under the name `nix` (./_classic.nix).
#
# Opt-in twice over, because this changes what `nix` means in a shell: the host feature list
# (hosts/<host>/default.nix or a profile -> "hm-iets") is the gate, and `features.iets.enable`
# defaults to false so listing the feature never installs it unasked.
#
# `iets` and `classic` are deliberately NOT declared parameters: the module system resolves every
# declared one from _module.args and ignores its default, so a host would fail on a missing `iets`.
# tests/iets.nix passes stubs instead, which is how the eval tier checks the wiring without
# downloading the asset. Parenthesised: application binds tighter than `or`.
{
  lib,
  config,
  pkgs,
  ...
} @ args: let
  cfg = config.features.iets;
  iets = args.iets or (pkgs.callPackage ./_package.nix {});

  # Built against the Nix this host selected rather than a second `pkgs.nix` lookup, so the farm
  # mirrors `nix.package` -- a host that pins a different Nix gets its fall-through to that one.
  # Nothing here touches `nix.package`: the daemon, `nixos-rebuild`, `home-manager` and every tool
  # iets does not dispatch on keep upstream's Nix.
  classic = pkgs.callPackage ./_classic.nix {
    inherit iets;
    nix = config.nix.package;
  };
in {
  options.features.iets.enable =
    lib.mkEnableOption "iets as the nix client on PATH, shadowing the classic nix commands"
    // {
      default = false;
    };

  config = lib.mkIf cfg.enable {
    # One module serves both modes. Home Manager's generation is `$HOME/.nix-profile`, and NixOS
    # puts it first in a login PATH (users-groups.nix:1000, ahead of programs/environment.nix's
    # `/run/current-system/sw`), so the farm wins the `nix` slot on a NixOS host too. Standalone
    # home-manager has no system path at all, so the same `home.packages` is the whole story there.
    home.packages = [iets classic];
  };
}
