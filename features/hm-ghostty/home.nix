{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.ghostty;
  # tackPins is in both package sets, so this reads the stable set; the pin, not the
  # nixpkgs rev, decides which Ghostty lands here.
  basePackage = pkgs.callPackage ./_package.nix {};
in {
  options.features.ghostty.enable =
    lib.mkEnableOption "Ghostty terminal emulator, packaged from the pkgforge AppImage"
    // {
      default = true;
    };

  config = lib.mkIf cfg.enable {
    programs.ghostty = {
      enable = true;
      package = basePackage;
    };
    fonts.fontconfig.enable = true;
  };
}
