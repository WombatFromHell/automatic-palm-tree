{hostLib, ...}: let
  myHome = {pkgs, ...}: {
    home.packages = with pkgs; [
      cachix
      pkgs.unstable.yt-dlp
      trash-cli
    ];

    features = {
      iets.enable = true;

      # gyro-s is the default model, the way the repo's run.sh loads it: the name is the llama-swap
      # id, the strata-server@ instance and ~/.config/polystrata/gyro-s.json.
      strata.router.enable = true;
      strata.router.models = ["gyro-s"];
    };
  };
in
  hostLib.mergeHome (
    hostLib.profiles ./methyl-base ["standalone"]
    ++ [
      {
        system = "x86_64-linux";
        # Manual testing: the pinned rylos/yazi build, on this host only.
        features = [
          "hm-dsh"
          "hm-iets"
          "hm-pi"
          "hm-strata"
          "hm-yazi"
        ];
        homeModules.josh = [myHome];
      }
    ]
  )
