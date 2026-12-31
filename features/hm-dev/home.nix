{
  lib,
  pkgs,
  config,
  ...
}: {
  home.packages = with pkgs;
    [
      # Dev tools
      alejandra
      aria2
      bats
      pkgs.unstable.diskwatch
      gh
      pkgs.unstable.lazygit
      pkgs.unstable.lazydocker
      nil
      nixd
      oras
      python314
      ruff
      rustup
      shellcheck
      shfmt
      statix
      ty
      uv
    ]
    # only add nerd-fonts if we're on NixOS
    ++ (lib.optionals config.flakeHost.isNixOS [
      nerd-fonts.jetbrains-mono
      nerd-fonts.fira-code
      nerd-fonts.iosevka
    ]);

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
    config = {
      global = {
        log_format = "";
      };
    };
  };
}
