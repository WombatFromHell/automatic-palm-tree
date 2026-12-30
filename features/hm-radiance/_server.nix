# The inference-server half of hm-radiance: the engine closure (./_package.nix), the wrapper that
# starts one model, and the unit llama-swap stops. Options are declared in ./home.nix; a model's
# config is userspace (<name>.yaml under ~/.config/radiance) or runConfigs, and the wrapper passes it
# through untouched -- radiance reads its own YAML shape natively (--config), so there is no store
# path to rewrite.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ccacheLib,
  ...
}: let
  cfg = config.features.radiance;
  inherit (cfg) gpuTargets;

  # The engine compiles for the named cards: gpuTargets (./home.nix) is the whole interface.
  engine = pkgs.callPackage ./_package.nix {inherit gpuTargets ccacheLib;};

  # Opt-in exl3 plugins (./_exl3_plugin.nix), against the same pinned tree as the engine. The
  # callPackage stays lazy behind optionals: the derivation is only forced when enabled.
  exl3Drv = pkgs.callPackage ./_exl3_plugin.nix {inherit gpuTargets ccacheLib engine;};
  exl3Plugins = lib.optionals cfg.with-exl3.enable [exl3Drv];

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  radianceServer = pkgs.writeShellApplication {
    name = "radiance-server";
    text = builtins.readFile ./radiance-server.sh;
  };

  # runConfigs is the model this feature has not been given a config for, shipped as a directory of
  # documents the wrapper falls back to. The value is radiance's own YAML text, verbatim.
  fallbackConfigs =
    pkgs.linkFarm "radiance-configs"
    (lib.mapAttrs' (name: doc: lib.nameValuePair "${name}.yaml" (builtins.toFile "${name}.yaml" doc))
      cfg.runConfigs);
in {
  config.home.packages =
    [engine]
    ++ lib.optionals cfg.router.enable [radianceServer]
    ++ exl3Plugins;

  # memlock defaults true and is left alone: radiance mlocks resident weights, so the unit needs
  # LimitMEMLOCK=infinity (docs/DOCKER.md), which the helper already sets.
  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "radiance-server";
    description = "Radiance inference server";
    exe = lib.getExe radianceServer;
    router = config.features.llamaswap;
    env =
      [
        "RADIANCE_RUN=${engine}/bin/radiance"
        "RADIANCE_FALLBACK_DIR=${fallbackConfigs}"
      ]
      # RADIANCE_HOME is the engine's colon-separated plugin-home list; the repo's own serve
      # scripts pass plugin tree + engine share dir (tools/convert.sh:17), so mirror that.
      ++ lib.optionals cfg.with-exl3.enable [
        "RADIANCE_HOME=${exl3Drv}/home:${engine}/share/radiance"
      ];
  });
}
