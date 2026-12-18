{hostLib, ...}: let
  myHome = {pkgs, ...}: {
    home.packages = with pkgs; [
      cachix
      pkgs.unstable.yt-dlp
      trash-cli
    ];

    features = {
      iets.enable = true;
      caldera.router.enable = true;
    };
  };
in
  hostLib.mergeHome (
    hostLib.profiles ./methyl-base ["standalone"]
    ++ [
      {
        features = [
          "hm-caldera"
          "hm-dsh"
          "hm-iets"
          "hm-llamaswap"
          "hm-pi"
          "hm-piweb"
          "hm-yazi"
        ];
        homeModules.josh = [myHome];
      }
    ]
  )
