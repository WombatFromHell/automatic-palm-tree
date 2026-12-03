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
# data folder -- ships inside that engine's output, so the wrapper points PYTHONPATH and any
# `terminal/` path in a run config at it.
# A run config stays userspace (<name>.json under configDir, PolyStrata's own JSON shape): this
# feature names the file it reads, it never writes one -- except runConfigs, which ships a config
# in the store for a model PolyStrata never wrote one for. Its data root is the Terminal's own
# settings.json, and only that root's own layout (Strata-data -> models/Strata-data) is the
# user's to make.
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

  options.features.strata = {
    # The GPU interface of the build in one option: the code objects it compiles and the tuning
    # tables it copies are the same list, so a card is named once, not twice.
    gpuTargets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["gfx1200" "gfx1201"];
      description = ''
        gfx architectures Strata is compiled for. The RX 9070 names both RDNA4 architectures; an
        empty list is refused, because HIP is the only backend this feature ships.
      '';
    };

    # The server half is configuration, so it is an option: address, ports, idle TTL, and where the
    # userspace run configs and the data root live. Nothing here generates a run config.
    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address the inference API and the router bind on.";
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 9932;
      description = ''
        Port PolyStrata's Terminal serves the OpenAI and Anthropic endpoints on. llama-swap fronts
        it, so clients never talk to this port.
      '';
    };

    configDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.config/polystrata";
      description = ''
        Where the userspace run configs live: <name>.json for every name in router.models.
      '';
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/mnt/data0/strata";
      description = ''
        PolyStrata's data root, the cwd a run config's relative paths resolve against.
        STRATA_DATA_DIR overrides it for a shell run.
      '';
    };

    # PolyStrata writes run configs; these are the models it has not written one for, so the
    # fields are its own config keys and the wrapper only adds `exe`.
    runConfigs = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          args = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = "The engine flags: --pack, the GGUF, ctx, --mtp, the cache knobs.";
          };
          env = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = {};
            description = "Environment for the engine process, e.g. STRATA_RESIDENT_PIN.";
          };
          cwd = lib.mkOption {
            type = lib.types.str;
            default = ".";
            description = "Where the config's relative paths resolve; the wrapper cds to dataDir.";
          };
          tokenizer = lib.mkOption {
            type = lib.types.str;
            description = ''
              The model's tokenizer directory. Required: the store's Terminal ships no default
              tokenizer, so a config without one is refused before it runs.
            '';
          };
          backend = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Engine family, e.g. hip.";
          };
          gpu = lib.mkOption {
            type = lib.types.nullOr lib.types.int;
            default = null;
            description = "Card to run on, as nvidia-smi numbers them.";
          };
          model_name = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "The name the drafting hints use.";
          };
        };
      });
      default = {};
      description = ''
        Run configs this feature writes into the store, for names in router.models that have no
        <configDir>/<name>.json. PolyStrata's own config keys; `exe` is always the store engine.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of PolyStrata, which loads a model on request and unloads it when idle
      '';

      port = lib.mkOption {
        type = lib.types.port;
        default = 9931;
        description = "Port llama-swap listens on; this is the port clients use.";
      };

      ttl = lib.mkOption {
        type = lib.types.int;
        default = 300;
        description = ''
          Seconds a model may sit idle before llama-swap unloads it, which runs systemctl stop and
          releases the VRAM. 0 disables unloading.
        '';
      };

      models = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = ''
          Model names to route. One name is the llama-swap model id, the strata-server@ instance
          and the run config file name under configDir.
        '';
      };
    };
  };
}
