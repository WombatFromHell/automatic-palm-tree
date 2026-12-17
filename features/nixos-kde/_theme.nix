{
  lib,
  optLib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.theming;
  breezePkgs = pkgs.kdePackages;
in {
  options.features.theming = {
    enable = lib.mkEnableOption "consistent default theming across Qt, GTK, and Wayland" // {default = true;};

    gtkTheme = {
      name = optLib.strOpt "Name of the GTK theme." "Breeze-Dark";
      package = lib.mkOption {
        type = lib.types.package;
        default = breezePkgs.breeze-gtk;
        description = "Package providing the GTK theme.";
      };
    };

    iconTheme = {
      name = optLib.strOpt "Name of the icon theme." "breeze-dark";
      package = lib.mkOption {
        type = lib.types.package;
        default = breezePkgs.breeze-icons;
        description = "Package providing the icon theme.";
      };
    };

    cursorTheme = {
      name = optLib.strOpt "Name of the cursor theme." "breeze_cursors";
      package = lib.mkOption {
        type = lib.types.package;
        default = breezePkgs.breeze;
        description = "Package providing the cursor theme.";
      };
      size = optLib.intOpt "Size of the cursor (e.g., 24, 32, 48 for HiDPI)." 32;
    };

    qt = {
      platformTheme = optLib.strOpt "Qt platform theme." "kde";
      style = optLib.strOpt "Qt widget style." "breeze-dark";
      colorScheme = optLib.strOpt "KDE/Qt color scheme name." "BreezeDark";
    };
  };

  config = lib.mkIf cfg.enable {
    # Qt Theming
    qt = {
      enable = true;
      platformTheme.name = cfg.qt.platformTheme;
      style.name = cfg.qt.style;
    };

    # GTK 2 & 3 Theming
    gtk = {
      enable = true;
      theme = {
        name = cfg.gtkTheme.name;
        package = cfg.gtkTheme.package;
      };
      iconTheme = {
        name = cfg.iconTheme.name;
        package = cfg.iconTheme.package;
      };

      # GTK4 Theming: Explicitly adopt 26.05+ behavior
      gtk4.theme = lib.mkDefault null;
      gtk2.configLocation = "${config.xdg.configHome}/gtk-2.0/gtkrc";
    };
  };
}
