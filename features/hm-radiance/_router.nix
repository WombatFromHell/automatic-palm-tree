# The router half of hm-radiance: radiance *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# A model is a config document, not a Nix entry: every <name>.yml under ~/.config/radiance
# (RADIANCE_CONFIG_DIR overriding) is routed, plus the names runConfigs ships, which only Nix can know
# at eval. The name is the llama-swap id, the radiance-server@ instance and the config file stem, so one
# string is the whole entry.
#
# The list is written at run time into the router's fragment dir as radiance.yaml, because the configs
# are userspace files eval cannot see. Each document carries its own `server.host`/`server.port`, so
# the proxy is read per model and two loaded models never share a listener; that means a YAML parser at
# run time (python3 + pyyaml), where hm-caldera uses jq because its configs are JSON -- radiance's
# config is YAML-only. Only `models` is contributed, since two sources setting the same top-level
# scalar is a merge error.
#
# llama-swap execs cmd as program+args and never through a shell, so cmd is routerKeep plus the name:
# it holds llama-swap's process open for the engine's whole lifetime (see lib/inference-router.nix).
# Both cmd and cmdStop are absolute store paths -- llama-swap inherits the unit's PATH, and a bare name
# there would depend on it. An idle model is unloaded by its own ttl; a hung engine is recovered by
# `systemctl --user restart radiance-server@<model>.service`, which llama-swap does not have to know
# about.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.radiance;
  router = config.features.llamaswap;

  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "radiance-router-keep";
    unit = "radiance-server@";
  };

  # Everything the writer needs from eval is baked into its text: the keeper, systemctl, the ttl, the
  # fragment dir and runConfigs as a JSON file. Only the userspace documents are read at run time.
  nixDocs = builtins.toFile "radiance-router-nix-docs.json" (builtins.toJSON cfg.runConfigs);
  # Radiance opts into the shared writer's compatibility policy: native YAML discovery,
  # served-name IDs, stem-based units, JSON output, absolute commands, and capabilities-only
  # rewrite suppression. The engine launcher remains native pass-through.
  fragmentWriter = inferenceRouter.mkFragmentWriter {
    pkgs = pkgs;
    name = "radiance";
    fragmentDir = router.fragmentDir;
    portDefault = 8000;
    ttl = cfg.router.ttl;
    format = "radiance";
    extraDocs = nixDocs;
    keep = lib.getExe routerKeep;
    systemctl = "${pkgs.systemd}/bin/systemctl";
  };

  wiring = inferenceRouter.mkRouterWiring {
    name = "radiance";
    refreshDescription = "Regenerate radiance's llama-swap fragment from its config documents";
    watchDescription = "Watch radiance's config dir for new models";
    watchDir = "%h/.config/radiance";
    execStart = lib.getExe fragmentWriter;
  };
in {
  config = {
    # The generator is on PATH so a refresh is a command, not a restart.
    home.packages = lib.optionals cfg.router.enable [routerKeep fragmentWriter];
    # Exported so suites and smoke.sh can run the writer without installing it.
    features.radiance.fragmentWriter = fragmentWriter;

    systemd.user.services = lib.mkIf cfg.router.enable wiring.services;
    systemd.user.paths = lib.mkIf cfg.router.enable wiring.paths;

    # radiance contributes models to a router it does not own, so a host that lists only hm-radiance
    # has models nothing renders -- a config error, not a silently missing router.
    assertions = lib.mkIf cfg.router.enable [
      {
        assertion = router.active;
        message = ''
          features.radiance.router.enable needs "hm-llamaswap" in the host's feature list:
          radiance contributes models to the router, and nothing renders them without it.
        '';
      }
    ];
  };
}
