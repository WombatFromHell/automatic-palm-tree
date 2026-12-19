# The inference-server half of hm-caldera: the engine closure (./_package.nix), the wrapper that
# starts one model, and the unit llama-swap stops. Options are declared in ./home.nix; a model's
# run config is userspace (<name>.json under ~/.config/caldera) or runConfigs, and the wrapper
# passes it through untouched -- caldera reads its own JSON shape natively (--config), so there is
# no store-path field to rewrite.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ccacheLib,
  ...
}: let
  cfg = config.features.caldera;
  inherit (cfg) gpuTargets;

  # The engine compiles for the named cards: gpuTargets (./home.nix) is the whole interface.
  engine = pkgs.callPackage ./_package.nix {inherit gpuTargets ccacheLib;};

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  calderaServer = pkgs.writeShellApplication {
    name = "caldera-server";
    text = builtins.readFile ./caldera-server.sh;
  };

  # runConfigs is the model this feature has not been given a config for, shipped as a directory
  # of documents the wrapper falls back to. The value is caldera's own JSON shape, verbatim.
  fallbackConfigs =
    pkgs.linkFarm "caldera-run-configs"
    (lib.mapAttrs' (name: c:
      lib.nameValuePair "${name}.json" (builtins.toFile "${name}.json" (builtins.toJSON c)))
    cfg.runConfigs);
in {
  config.home.packages =
    [engine]
    ++ lib.optionals cfg.router.enable [calderaServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "caldera-server";
    description = "Caldera inference server";
    exe = lib.getExe calderaServer;
    router = config.features.llamaswap;
    env = [
      "CALDERA_RUN=${engine}/bin/caldera-serve"
      "CALDERA_FALLBACK_DIR=${fallbackConfigs}"
      "CALDERA_HOST=${cfg.bindAddress}"
      "CALDERA_PORT=${toString cfg.serverPort}"
    ];
  });
}
