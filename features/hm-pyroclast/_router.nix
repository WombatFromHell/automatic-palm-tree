# The router half of hm-pyroclast: pyroclast *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# The fragment is rendered at run time from the config dir: every ~/.config/pyroclast/<name>.yaml
# (.json is a backup) is one routed model, named after the llama-swap id, the unit instance and the
# file stem, so the
# keeper, the stop command, the proxy and the ttl are all derived from the document. The fragment
# file is named after the feature, which is how hm-llamaswap's inferred allowlist keeps it.
#
# llama-swap execs cmd as program+args and never through a shell, so cmd is the keeper plus the
# instance name: it holds llama-swap's process open for the engine's whole lifetime (see
# lib/inference-router.nix). cmd and cmdStop use command names resolved from llama-swap's inherited
# PATH -- mkRouterConfig puts the keeper on PATH while the router is on (tests/inference-router.nix
# asserts fragments bake no store paths).
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.pyroclast;
  router = config.features.llamaswap;
  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "pyroclast-router-keep";
    unit = "pyroclast-server@";
  };
  fragmentWriter = inferenceRouter.mkFragmentWriter {
    inherit pkgs;
    name = "pyroclast";
    inherit (router) fragmentDir;
    portDefault = cfg.serverPort;
    extraArgs = cfg.extraServeArgs;
    ttl = cfg.router.ttl;
    inherit (cfg) maxTokens;
    unit = "pyroclast-server";
  };
in {
  config = inferenceRouter.mkRouterConfig {
    name = "pyroclast";
    enable = cfg.router.enable;
    inherit router routerKeep fragmentWriter;
    refreshDescription = "Render pyroclast's llama-swap fragment";
    watchDescription = "Watch pyroclast's config dir for new models";
    watchDir = "%h/.config/pyroclast";
    assertionMessage = ''
      features.pyroclast.router.enable needs "hm-llamaswap" in the host's feature list:
      pyroclast contributes its model to the router, and nothing renders it without hm-llamaswap.
    '';
  };
}
