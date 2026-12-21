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
  # GPU discovery stays on the host's mesa, deliberately (decision 2026-12-21): zed is unwrapped,
  # so it injects no driver env and leaks nothing into its shell/LSP/task children. A wrap was
  # queued behind a terminal spawn-point scrub and is dropped -- see
  # .pi/HANDOFF-graphics-env-leak.md item 1 for why pinning cannot be made env-free.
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
