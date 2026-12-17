# The inference-server half of hm-polystrata: the engine closure (the prebuilt strata-poly asset
# plus the Terminal tree and its shim), the wrapper that starts one model, and the unit llama-swap
# stops. Options are declared in ./home.nix; a model's run config is userspace
# (<name>.json under ~/.config/polystrata) or runConfigs, and the wrapper rewrites only what is a
# store path: exe and any data/ path.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.polystrata;

  # The engine is the release asset itself: callPackage supplies stdenv, patchelf,
  # tackPins and the package set. There is no GPU interface here -- the asset covers gfx1200 and
  # gfx1201, so RDNA4 is fixed and nothing is compiled (./_package.nix).
  engine = pkgs.callPackage ./_package.nix {};

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  polystrataServer = pkgs.writeShellApplication {
    name = "polystrata-server";
    runtimeInputs = [pkgs.jq];
    text = builtins.readFile ./polystrata-server.sh;
  };
  # runConfigs is the model this feature has not been given a config for, shipped as a directory
  # of configs the wrapper falls back to. Nulls are dropped, so an unset field is absent from the
  # JSON rather than null in it.
  fallbackConfigs =
    pkgs.linkFarm "polystrata-run-configs"
    (lib.mapAttrs' (name: c:
      lib.nameValuePair "${name}.json"
      (builtins.toFile "${name}.json" (builtins.toJSON (lib.filterAttrs (_: v: v != null) c))))
    cfg.runConfigs);
in {
  # Declaring an option means the module system wants the config explicit, not bare on the top
  # level; pack pulls for --loop-model happen from the shell, outside the Terminal.
  config.home.packages =
    [engine pkgs.unstable.huggingface-cli]
    ++ lib.optionals cfg.router.enable [polystrataServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "polystrata-server";
    description = "PolyStrata inference server";
    exe = lib.getExe polystrataServer;
    router = config.features.llamaswap;
    env = [
      "POLYSTRATA_ENGINE=${engine}/bin/strata-poly"
      "POLYSTRATA_RUN=${engine}/bin/polystrata-cli"
      "POLYSTRATA_FALLBACK_DIR=${fallbackConfigs}"
      "POLYSTRATA_DATA_DIR=${cfg.dataDir}"
      "POLYSTRATA_HOST=${cfg.bindAddress}"
      "POLYSTRATA_PORT=${toString cfg.serverPort}"
    ];
  });
}
