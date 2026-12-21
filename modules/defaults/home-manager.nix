_: {
  # Any configuration warning fails the build; Home Manager throws on failed assertions when
  # its activation package is forced, and nixpkgs' assertions module declares both options.
  imports = [../warnings-gate.nix];
  manual = {
    html.enable = false;
    json.enable = false;
    manpages.enable = false;
  };
  programs.home-manager.enable = true;
  home.stateVersion = "24.11";
}
