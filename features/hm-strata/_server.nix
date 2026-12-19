# The inference-server half of hm-strata: the engine closure (engines + the flake's strata-cli,
# which carries its own Python), the wrapper that starts one model, and the unit llama-swap stops.
# Options are declared
# in ./home.nix; a model's run config is userspace (<name>.json under ~/.config/strata) or runConfigs,
# and the wrapper rewrites only what is a store path: exe and any data/ path.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ccacheLib,
  ...
}: let
  cfg = config.features.strata;

  # The engine compiles the EXL3 engines for the named cards: gpuTargets (./home.nix) is the whole
  # GPU interface the derivation takes. callPackage supplies the rest (tackPins, stdenv); the
  # fork's engines.nix brings cmake, ninja, patchelf, ccache and TheRock's ROCm SDK.
  inherit (cfg) gpuTargets;
  engine = pkgs.callPackage ./_package.nix {inherit gpuTargets ccacheLib;};

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  strataServer = pkgs.writeShellApplication {
    name = "strata-server";
    runtimeInputs = [pkgs.jq];
    text = builtins.readFile ./strata-server.sh;
  };
  # Strata writes run configs; runConfigs is the model it has not written one for, shipped as
  # a directory of configs the wrapper falls back to. Nulls are dropped, so an unset field is
  # absent from the JSON rather than null in it.
  fallbackConfigs =
    pkgs.linkFarm "strata-run-configs"
    (lib.mapAttrs' (name: c:
      lib.nameValuePair "${name}.json"
      (builtins.toFile "${name}.json" (builtins.toJSON (lib.filterAttrs (_: v: v != null) c))))
    cfg.runConfigs);
in {
  # Declaring an option means the module system wants the config explicit, not bare on the top
  # level; GGUF pulls for --loop-model happen from the shell, outside the Terminal.
  config.home.packages =
    [engine pkgs.unstable.huggingface-cli]
    ++ lib.optionals cfg.router.enable [strataServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "strata-server";
    description = "Strata inference server";
    exe = lib.getExe strataServer;
    router = config.features.llamaswap;
    env = [
      "STRATA_ENGINE=${engine}/bin/strata"
      "STRATA_RUN=${engine}/bin/strata-cli"
      "STRATA_FALLBACK_DIR=${fallbackConfigs}"
      "STRATA_DATA_DIR=${cfg.dataDir}"
      "STRATA_HOST=${cfg.bindAddress}"
      "STRATA_PORT=${toString cfg.serverPort}"
    ];
  });
}
