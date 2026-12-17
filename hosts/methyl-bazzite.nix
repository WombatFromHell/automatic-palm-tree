{hostLib, ...}: let
  myHome = {pkgs, ...}: {
    home.packages = with pkgs; [
      cachix
      pkgs.unstable.yt-dlp
      trash-cli
    ];

    features = {
      iets.enable = true;
      strata.router.enable = true;
      polystrata.router.enable = true;
      caldera.router.enable = true;
    };
  };
in
  hostLib.mergeHome (
    hostLib.profiles ./methyl-base ["standalone"]
    ++ [
      {
        features = [
          "hm-iets"
          "hm-llamaswap"
          "hm-pi"
          "hm-piweb"
          "hm-strata"
          "hm-polystrata"
          "hm-caldera"
          "hm-yazi"
        ];
        homeModules.josh = [myHome];
      }
    ]
  )
