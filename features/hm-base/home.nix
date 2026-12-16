{
  lib,
  pkgs,
  ...
}: {
  home.packages = with pkgs;
    [
      # CLI utilities
      pkgs.unstable.atuin
      bat
      duf
      eza
      fd
      fzf
      pkgs.unstable.neovim
      nvd
      pv
      rdfind
      ripgrep
      starship
      topgrade
      pkgs.unstable.tmux
      tuckr
      zoxide

      # linux-only packages
      btdu
      duperemove
      fish
      helix
      ncdu
      squashfuse
    ]
    # tack 2.x is read through its own input. The cache that publishes the tagged build is declared
    # by nixos-base on NixOS hosts and injected by bootstrap.sh for a standalone switch, so the home
    # side guards the arch only. `programs.tack.enable` is never used -- home-manager release-26.05
    # has no tack module, and nixpkgs' one installs tack 1.x, whose CLI has no `tag`/`tags_from`.
    ++ lib.optionals pkgs.stdenv.hostPlatform.isx86_64
    [pkgs.flakePackages.tack.${pkgs.stdenv.hostPlatform.system}.tack];
}
