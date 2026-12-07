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
      llama.router.enable = true;
    };
  };
in
  hostLib.mergeHome (
    hostLib.profiles ./methyl-base ["standalone"]
    ++ [
      {
        features = [
          "hm-dsh"
          "hm-iets"
          "hm-llama"
          "hm-llamaswap"
          "hm-pi"
          "hm-strata"
          "hm-yazi"
        ];
        homeModules.josh = [myHome];
      }
    ]
  )
