{hostLib, ...}: let
  myHome = {pkgs, ...}: {
    home.packages = with pkgs; [
      cachix
      pkgs.unstable.huggingface-cli
      pkgs.unstable.yt-dlp
      trash-cli
    ];

    features = {
      iets.enable = true;
      pyroclast.router.enable = true;
      valinor.router.enable = true;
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
          "hm-llamaswap"
          "hm-pi"
          "hm-pyroclast"
          "hm-tmux"
          "hm-valinor"
          "hm-yazi"
        ];
        homeModules.josh = [myHome];
      }
    ]
  )
