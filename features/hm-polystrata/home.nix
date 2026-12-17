# 'hm-polystrata': PolyStrata's strata-poly inference engine, served beside the untouched
# 'hm-strata'. Opt-in through the host feature list (hosts/<host>/default.nix or a profile ->
# "hm-polystrata"), like every other feature -- the feature list is the gate, no extra enable flag.
#
# The engine is the prebuilt release asset, not a source build: one strata-poly binary for the
# RDNA4 family (gfx1200+gfx1201), with its ROCm 10.2 runtime, hipBLASLt tuning tables and expert
# profiles extracted beside it in the store (see ./_package.nix). Nothing is written outside the
# store. The Terminal that serves it ships from the release's own tag on a nix Python.
#
# This module is the options; ./_server.nix ships the engine and the per-model unit, ./_router.nix
# contributes the models to the shared llama-swap router (features/hm-llamaswap), which owns the
# listener. The wrapper rewrites two fields: `exe`, which may name a binary beside the default,
# and a profile path (`data/…` or `terminal/data/…`) into the tree beside the engine, unless the
# data root holds that file itself.
#
# A run config stays userspace (<name>.json under ~/.config/polystrata -- never the Strata
# project's ~/.config/strata, so the two features cannot collide): this feature names the file it
# reads, it never writes one -- except runConfigs, which ships a config in the store for a model
# it has not been given one for. Its data root is the cwd a run config's relative paths resolve
# against, and only that root's own layout is the user's to make.
#
# Pin requirements (.tack/pins.toml): two pins, bumped by hand together -- a bare `tack update`
# never moves them.
#   `polystrata-engine`  the release asset; its name carries the src hash no tag derives, so a
#                        bump is the hand act of replacing the url with the new release's asset.
#   `polystrata-terminal` github:simplexai-labs/PolyStrata at the release's own tag; its rev must
#                        equal BUILD.json's `commit` inside the engine asset, which keeps engine
#                        and Terminal in lockstep.
{
  config,
  lib,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  options.features.polystrata = {
    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders polystrata's fragment into the llama-swap store.";
    };

    # The server half is configuration, so it is an option: address, port, idle TTL, and where the
    # userspace run configs and the data root live. The router's own address and port are
    # features.llamaswap's, not this feature's. Nothing here generates a run config.
    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address PolyStrata's inference API binds on.";
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 9933;
      description = ''
        Port PolyStrata's Terminal serves the OpenAI and Anthropic endpoints on. llama-swap fronts
        it, so clients never talk to this port. Beside hm-strata's 9932, never the same one.
      '';
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.local/share/polystrata";
      description = ''
        PolyStrata's data root, the cwd a run config's relative paths resolve against; the server
        wrapper creates it on first start. POLYSTRATA_DATA_DIR overrides it for a shell run.
      '';
    };

    # Run configs are userspace files; these are the models this feature ships one for, so the
    # fields are the engine's own config keys and the wrapper only adds `exe`.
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
              The model's tokenizer directory. Required: the store ships no default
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
        Run configs this feature writes into the store, for models it has not been given one for.
        Their names are routed too, alongside the ones found in ~/.config/polystrata. The engine's
        own config keys; `exe` is always the store engine. Weights are absolute under dataDir, and
        the release's own profiles ship at <store>/bin/profiles/ -- copy one into the data root or
        name it absolutely to use it.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of PolyStrata, which loads a model on request and unloads it when idle.
        Needs "hm-llamaswap" in the host's feature list: polystrata contributes models to that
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
