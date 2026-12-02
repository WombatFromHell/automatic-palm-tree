{hostLib, ...}: let
  myHome = {pkgs, ...}: {
    home.packages = with pkgs; [
      cachix
      pkgs.unstable.yt-dlp
      trash-cli
    ];

    features.iets.enable = true;
  };
in
  hostLib.mergeHome (
    hostLib.profiles ./methyl-base ["standalone"]
    ++ [
      {
        system = "x86_64-linux";
        # Manual testing: the pinned rylos/yazi build, on this host only.
        features = ["hm-yazi" "hm-dsh" "hm-pi" "hm-iets"];
        homeModules.josh = [myHome];
      }
    ]
  )
