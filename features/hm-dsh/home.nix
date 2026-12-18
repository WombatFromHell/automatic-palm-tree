{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.dsh;
  # tackPins is in both package sets, so this reads the stable set; the pin, not the
  # nixpkgs rev, decides which DeepSeek Harness lands here.
  basePackage = pkgs.callPackage ./_package.nix {};

  # The AppDir carries its own GL/EGL/gbm stack, but the *drivers* come from the host: on a
  # non-NixOS host that is nixGL, on NixOS the wrapper is a no-op (see
  # modules/defaults/home-manager.nix).
  dshPackage = config.lib.nixGL.wrapGpu basePackage;
in {
  options.features.dsh.enable =
    lib.mkEnableOption "DeepSeek Harness desktop client, packaged from the pinned release tarball"
    // {
      default = true;
    };

  config = lib.mkIf cfg.enable {
    home.packages = [dshPackage];
  };
}
