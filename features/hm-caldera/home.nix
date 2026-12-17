# 'hm-caldera': Caldera's basalt engine serving Qwen4-35B-A3B .basalt packs, beside the untouched
# 'hm-strata' and 'hm-polystrata'. Opt-in through the host feature list, like every other feature
# -- the feature list is the gate, no extra enable flag. Qwen4-only: this box has no other pack
# family, so nothing here wires another one.
#
# The engine is built from source against TheRock (see ./_package.nix). Run configs are userspace
# JSON in caldera's own v2 shape (<name>.json under ~/.config/caldera -- XDG config home); the
# feature names the file it reads, it never writes one, except runConfigs, which ships a document
# in the store for a model it has not been given one for. The wrapper passes the file through
# untouched: caldera resolves every path itself, relative to the config file (serve/config.py's
# CONFIG_PATHS), so fragments name packs absolutely and there is no data root to rewrite into --
# the server's only runtime write is <config>.totals.json beside the config. Hence no dataDir
# option: nothing would read it.
#
# Pin requirements (.tack/pins.toml): one pin, `caldera` (github:yassinsolim/caldera ref main),
# frozen -- a bare `tack update` never moves it; bump by hand with `tack update caldera`.
{
  config,
  lib,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  options.features.caldera = {
    # The GPU interface of the build in one option: the code objects the engine is compiled for.
    gpuTargets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["gfx1201"];
      description = ''
        gfx architectures Caldera is compiled for. One entry here, the RX 9070 XT's gfx1201;
        name more only when the box carries another card. An empty list is refused, because
        HIP is the only backend this feature ships.
      '';
    };

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders caldera's fragment into the llama-swap store.";
    };

    # The server half is configuration, so it is an option: address, port. The router's own
    # address and port are features.llamaswap's, not this feature's. Nothing here generates a
    # run config.
    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Caldera's inference API binds on.";
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 9934;
      description = ''
        Port Caldera serves the OpenAI-compatible endpoints on. llama-swap fronts it, so clients
        never talk to this port. Beside hm-strata's 9932 and hm-polystrata's 9933, never the same.
      '';
    };

    # Run configs are userspace files; these are the models this feature ships one for. The value
    # is a whole caldera v2 config document ({"version": 2, "models": [...], ...}), passed to the
    # engine verbatim -- caldera validates it at start and fails the unit loudly on a bad key, so
    # no option here re-types its keys. Their names are routed too, alongside the ones found in
    # ~/.config/caldera.
    runConfigs = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = {};
      description = ''
        Run config documents this feature writes into the store, for models it has not been given
        one for. Name packs absolutely: a relative "model" resolves against the config file's own
        directory, and the shipped ones live in the read-only store.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of Caldera, which loads a model on request and unloads it when idle.
        Needs "hm-llamaswap" in the host's feature list: caldera contributes models to that
        router, it does not own a listener.
      '';

      ttl = lib.mkOption {
        type = lib.types.int;
        default = 300;
        description = ''
          Seconds a model may sit idle before llama-swap unloads it, which runs systemctl stop and
          releases the VRAM. 0 disables unloading.
        '';
      };
    };
  };
}
