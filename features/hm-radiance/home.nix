# 'hm-radiance': radiance serving .rad containers and HF checkpoints, beside 'hm-strata',
# 'hm-polystrata' and 'hm-caldera'. Opt-in through the host feature list, like every other feature --
# the feature list is the gate, no extra enable flag. One process per model: the router's entry for a
# name starts radiance-server@<name>, which serves that one config document and nothing else.
#
# The engine is built from source against TheRock (see ./_package.nix). Model configs are userspace
# YAML in radiance's own shape (<name>.yaml under ~/.config/radiance -- XDG config home); the feature
# names the file it reads, it never writes one, except runConfigs, which ships a document in the store
# for a model it has not been given one for. The wrapper passes the file through untouched: radiance
# resolves every path itself (server.host/port and each model's `model` are read natively by
# --config), so there is no data root to rewrite into and hence no bindAddress/serverPort option --
# a document's own listen address *is* the router's proxy, and the writer reads it per model.
#
# Pin requirements (.tack/pins.toml): one pin, `radiance` (codeberg:StillDeadcode/radiance?ref=v2.10.1),
# not frozen -- a bare `tack update` leaves it alone; bump by hand with `tack update radiance`.
{
  config,
  lib,
  optLib,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  options.features.radiance = {
    # The GPU interface of the build in one option: the code objects the engine is compiled for.
    gpuTargets = optLib.strListOpt ''
      gfx architectures radiance is compiled for. One entry here, the RX 9070 XT's gfx1201;
      name more only when the box carries another card. An empty list is refused, because
      HIP is the only backend this feature ships.
    '' ["gfx1201"];

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders radiance's fragment into the llama-swap store.";
    };

    # Config documents are userspace files; these are the models this feature ships one for. The
    # value is a whole radiance YAML document (server:, memory:, models:), passed to the engine
    # verbatim -- radiance validates it at start and fails the unit loudly on a bad key, so no option
    # here re-types its keys. Their names are routed too, alongside the ones in ~/.config/radiance.
    runConfigs = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      description = ''
        Config documents this feature writes into the store, for models it has not been given one
        for. Name packs absolutely: a relative `model` resolves against the config file's own
        directory, and the shipped ones live in the read-only store.
      '';
    };

    # Out-of-tree GGUF plugins (gguf-on-radiance), built against the same pinned radiance tree as
    # the engine. The package lands in home.packages; pointing a server run's RAD_HOME at it is
    # the host's wiring.
    with-gguf = {
      enable = lib.mkEnableOption ''
        the gguf-on-radiance plugins (qwen4exp_gguf/q4g_kernels/ggufimport). Needs the tack pin
        `gguf-on-radiance` (the fork); the build is pure and ccache-shared with the engine.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of radiance, which loads a model on request and unloads it when idle.
        Needs "hm-llamaswap" in the host's feature list: radiance contributes models to that
        router, it does not own a listener.
      '';

      ttl =
        optLib.intOpt ''
          Seconds a model may sit idle before llama-swap unloads it, which runs systemctl stop and
          releases the VRAM. 0 disables unloading. radiance parks models inside its own process;
          this is the router's coarser reclaim across instances.
        ''
        300;
    };
  };
}
