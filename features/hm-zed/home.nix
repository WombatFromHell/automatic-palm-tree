{
  lib,
  config,
  optLib,
  pkgs,
  ...
}: let
  cfg = config.features.zed-editor;
  zed-custom = pkgs.callPackage ./_package.nix {};

  basePackage =
    if cfg.useFHS
    then zed-custom.fhs
    else zed-custom.noFHS;

  zedPackage = config.lib.nixGL.wrapGpu basePackage;
in {
  options.features.zed-editor = {
    enable = lib.mkEnableOption "Zed-Preview high-performance code editor" // {default = true;};
    useFHS = optLib.boolOpt "Wrap Zed in a FHS environment for extension tooling compatibility." false;
  };
  config = lib.mkIf cfg.enable {
    programs.zed-editor = {
      enable = true;
      package = zedPackage;
    };
    fonts.fontconfig.enable = true;
  };
}
