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
      radiance = {
        router.enable = true;
        with-gguf.enable = true;
      };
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
          "hm-piweb"
          "hm-radiance"
          "hm-tmux"
          "hm-yazi"
        ];
        homeModules.josh = [myHome];
      }
    ]
  )
