# 'hm-strata': PolyStrata's AMD inference engine, built from the .tack pin (see ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile -> "hm-strata"), like
# every other feature -- the feature list is the gate, no extra enable flag.
#
# The engine is the whole install: `strata`, its card probe `strata-device`, the picture readers and
# the hipBLASLt tuning tables, all beside one another because PolyStrata resolves its companions by
# path. Nothing is written outside the store, so `tack update strata` is what moves it.
#
# This module is the options; ./_server.nix ships the engine and the per-model unit, ./_router.nix
# fronts them with llama-swap. The Terminal -- the Python app that owns the models, settings and the
# data folder -- is not shipped here, only pointed at this engine. A run config stays userspace
# (<name>.json under configDir, PolyStrata's own JSON shape): this feature names the file it reads,
# it never writes one. Its data root is the Terminal's own settings.json, and the repo layout is
# bridged there by two symlinks the user makes once (Strata-data -> models/Strata-data,
# terminal -> server/terminal).
#
# The tuning tables stay opt-in: STRATA_HIPBLASLT_TABLE=on (or the run config's hipblaslt_table) is
# what uses them. Upstream leaves them off outside gfx1151 because a table chooses which hipBLASLt
# solution runs the prompt's dense GEMMs, so answers differ in the last digits -- about 1% faster
# prompts and about 2% slower decode on gfx1201.
{
  lib,
  config,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  # The GPU interface of the build in one option: the code objects it compiles and the tuning tables
  # it copies are the same list, so a card is named once, not twice.
  options.features.strata.gpuTargets = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = ["gfx1200" "gfx1201"];
    description = ''
      gfx architectures Strata is compiled for. The RX 9070 names both RDNA4 architectures; an empty
      list is refused, because HIP is the only backend this feature ships.
    '';
  };

  # The server half is configuration, so it is an option: address, ports, idle TTL, and where the
  # userspace run configs and the data root live. Nothing here generates a run config.
  options.features.strata.bindAddress = lib.mkOption {
    type = lib.types.str;
    default = "127.0.0.1";
    description = "Address the inference API and the router bind on.";
  };

  options.features.strata.serverPort = lib.mkOption {
    type = lib.types.port;
    default = 9932;
    description = ''
      Port PolyStrata's Terminal serves the OpenAI and Anthropic endpoints on. llama-swap fronts it,
      so clients never talk to this port.
    '';
  };

  options.features.strata.configDir = lib.mkOption {
    type = lib.types.str;
    default = "${config.home.homeDirectory}/.config/polystrata";
    description = ''
      Where the userspace run configs live: <name>.json for every name in router.models.
    '';
  };

  options.features.strata.dataDir = lib.mkOption {
    type = lib.types.str;
    default = "/var/mnt/data0/strata";
    description = ''
      PolyStrata's data root, the cwd a run config's relative paths resolve against. STRATA_DATA_DIR
      overrides it for a shell run.
    '';
  };

  options.features.strata.router.enable = lib.mkEnableOption ''
    llama-swap in front of PolyStrata, which loads a model on request and unloads it when idle
  '';

  options.features.strata.router.port = lib.mkOption {
    type = lib.types.port;
    default = 9931;
    description = "Port llama-swap listens on; this is the port clients use.";
  };

  options.features.strata.router.ttl = lib.mkOption {
    type = lib.types.int;
    default = 300;
    description = ''
      Seconds a model may sit idle before llama-swap unloads it, which runs systemctl stop and
      releases the VRAM. 0 disables unloading.
    '';
  };

  options.features.strata.router.models = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [];
    description = ''
      Model names to route. One name is the llama-swap model id, the strata-server@ instance and the
      run config file name under configDir.
    '';
  };
}
