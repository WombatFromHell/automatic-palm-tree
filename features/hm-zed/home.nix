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
  # GPU discovery stays on the host's mesa for now: the graphics helper's wrap is queued for zed
  # behind the terminal spawn-point scrub (.pi/HANDOFF-graphics-env-leak.md item 1). When that
  # closes, wrap over pkgs.unstable.mesa -- the prebuilt-elf contract covers this patchelf'd
  # binary, and the _libs.nix inventory grows mesa + glvnd with it.
in {
  options.features.zed-editor = {
    enable = lib.mkEnableOption "Zed-Preview high-performance code editor" // {default = true;};
    useFHS = optLib.boolOpt "Wrap Zed in a FHS environment for extension tooling compatibility." false;
  };
  config = lib.mkIf cfg.enable {
    programs.zed-editor = {
      enable = true;
      package = basePackage;
    };
    fonts.fontconfig.enable = true;
  };
}
