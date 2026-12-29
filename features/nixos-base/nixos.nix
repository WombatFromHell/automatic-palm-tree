{
  config,
  lib,
  pkgs,
  ...
}: {
  time.timeZone = "America/Denver";

  i18n = {
    defaultLocale = "en_US.UTF-8";
    extraLocaleSettings = {
      LC_ADDRESS = "en_US.UTF-8";
      LC_IDENTIFICATION = "en_US.UTF-8";
      LC_MEASUREMENT = "en_US.UTF-8";
      LC_MONETARY = "en_US.UTF-8";
      LC_NAME = "en_US.UTF-8";
      LC_NUMERIC = "en_US.UTF-8";
      LC_PAPER = "en_US.UTF-8";
      LC_TELEPHONE = "en_US.UTF-8";
      LC_TIME = "en_US.UTF-8";
    };
  };

  environment.systemPackages = with pkgs;
    [
      cachix
      curl
      git
      neovim
      python3
      wget
    ]
    # tack 2.x is read through its own input, gated on the cache that publishes the tagged build:
    # without it the alternative is a 509 MB Rust build on the host. `programs.tack.enable` is not
    # used -- upstream's module installs tack 1.x, whose CLI has no `tag`/`tags_from`.
    ++ lib.optionals
    (pkgs.stdenv.hostPlatform.isx86_64 && lib.elem "tack" config.flakeCache.enable)
    [pkgs.flakePackages.tack.${pkgs.stdenv.hostPlatform.system}.tack];

  # A host that turns the cache off gets the registry's warning, not a silent slow build.
  flakeCache.required.tack = pkgs.stdenv.hostPlatform.isx86_64;

  programs = {
    firefox.enable = true;
    appimage = {
      enable = true;
      binfmt = true;
    };
    nix-ld.enable = true;
    fuse.enable = true;
  };

  services = {
    tailscale.enable = true;
    gvfs.enable = true;
  };
}
