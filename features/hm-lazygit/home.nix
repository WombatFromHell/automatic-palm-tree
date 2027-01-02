{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.lazygit;
  # The diffColors support comes from the tack pin in _package.nix, so the unstable set's
  # lazygit is only the buildGoModule base; the pin picks the tree.
  lazygit = pkgs.unstable.callPackage ./_package.nix {};
in {
  options.features.lazygit.enable =
    lib.mkEnableOption "lazygit (pinned to the diffColors commit)" // {default = true;};

  config = lib.mkIf cfg.enable {
    home.packages = [lazygit];
  };
}
