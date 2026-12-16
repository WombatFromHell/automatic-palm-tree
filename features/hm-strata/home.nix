# 'hm-strata': Strata's AMD inference engine, built from the .tack pin (see ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile -> "hm-strata"), like
# every other feature -- the feature list is the gate, no extra enable flag.
#
# The engine is the whole install: `strata` (the flash shape) and `strata-qwen4` (Qwen4-35B-A3B)
# beside one another, with the expert profiles and hipBLASLt tuning tables in the src tree beside
# them, because Strata resolves its companions by path. Nothing is written outside the store, and
# the pin is frozen -- see the pin requirements below.
#
# This module is the options; ./_server.nix ships the engine and the per-model unit, ./_router.nix
# contributes the models to the shared llama-swap router (features/hm-llamaswap), which owns the
# listener. The serving app (serve/server.py) ships inside the store CLI that rides along with
# the engines -- it carries its own Python -- so the wrapper runs no interpreter. It rewrites two
# fields: `exe`, which may name an engine variant built beside the default, and a profile path
# (`data/…` or `terminal/data/…`) into the src tree beside the engine, unless the data root holds
# that file itself.
# A run config stays userspace (<name>.json under ~/.config/strata, Strata's own JSON shape): this
# feature names the file it reads, it never writes one -- except runConfigs, which ships a config
# in the store for a model Strata never wrote one for. Its data root is the Terminal's own
# settings.json, and only that root's own layout (Strata-data -> models/Strata-data) is the
# user's to make.
#
# Pin requirements (.tack/pins.toml): two pins, both frozen -- a bare `tack update` never moves
# them; a bump is the hand act `tack update strata`, gated on the new tip building here.
#   `strata`          github:WombatFromHell/Strata (ref staging): the tree the engines are
#                     compiled from, and the src tree a run config resolves in.
#   `therock-nixos` TheRock's ROCm 10.2 SDK, whose lib hands the SDK with a hash per gfx arch.
# ./_package.nix builds both itself; no pin flake is imported. A repo-side fix would go through
# `tack patch add strata <file>` (tack vendors it under .tack/patches/ and hands the patched
# tree back under the same pin name); none is needed today, so the pin's tree is used raw.
#
# Two RDNA4 quirks a run config has to carry, both from the fork's README.md on the RX 9070 XT:
#   Qwen4-35B-A3B needs STRATA_HIP_WMMA=0. Its matrix-core prompt-attention path returns
#   non-finite logits past about 63 tokens at 16 query heads over 2 K/V heads, which the server
#   answers as HTTP 503; the fork measures no speed lost by turning it off.
#   The 20 GiB n-gram table (--ple-gguf) has to be lockable in RAM, so the unit sets
#   LimitMEMLOCK=infinity -- up to 6% faster in decode than a run that cannot lock it.
#
# The tuning tables stay opt-in: STRATA_HIPBLASLT_TABLE=on (or the run config's hipblaslt_table) is
# what uses them. Upstream leaves them off outside gfx1151 because a table chooses which hipBLASLt
# solution runs the prompt's dense GEMMs, so answers differ in the last digits -- about 1% faster
# prompts and about 2% slower decode on gfx1201.
{lib, ...}: {
  imports = [./_server.nix ./_router.nix];

  options.features.strata = {
    # The GPU interface of the build in one option: the code objects the engines are compiled for.
    # (Tuning tables are not copied -- they ship in the src tree, opt-in via a run config's env.)
    gpuTargets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["gfx1201"];
      description = ''
        gfx architectures Strata is compiled for. One entry here, the RX 9070 XT's gfx1201;
        name more only when the box carries another card. An empty list is refused, because
        HIP is the only backend this feature ships.
      '';
    };

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders strata's fragment into the llama-swap store.";
    };

    # The server half is configuration, so it is an option: address, port, idle TTL, and where the
    # userspace run configs and the data root live. The router's own address and port are
    # features.llamaswap's, not this feature's. Nothing here generates a run config.
    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Address Strata's inference API binds on.";
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 9932;
      description = ''
        Port Strata's Terminal serves the OpenAI and Anthropic endpoints on. llama-swap fronts
        it, so clients never talk to this port.
      '';
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/mnt/data0/strata";
      description = ''
        Strata's data root, the cwd a run config's relative paths resolve against.
        STRATA_DATA_DIR overrides it for a shell run.
      '';
    };

    # Strata writes run configs; these are the models it has not written one for, so the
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
        Run configs this feature writes into the store, for models Strata has not written one
        for. Their names are routed too, alongside the ones found in ~/.config/strata. Strata's own
        config keys; `exe` is always the store engine.

        A fragment that runs well on this card, in Strata's own JSON shape:
        `exe` picks the geometry (`strata` for Flash-Next, `strata-qwen4` for Qwen4-35B-A3B);
        `args` carries --pack, --native, --ple-gguf, --expert-profile, --max-context with
        --kv-resident, and --spec for the drafter; weights are absolute under dataDir, and the
        profile is relative (`data/expert-profile*.bin`) so one tuned by a routing trace in the
        data root wins over the store's neutral one; `tokenizer` is the pack's own tokenizer
        directory; `env` carries STRATA_HIP_WMMA=0 for Qwen4 (README.md: non-finite logits past
        about 63 tokens otherwise) and STRATA_RESIDENT_PIN=0 when the RAM budget is tight.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of Strata, which loads a model on request and unloads it when idle.
        Needs "hm-llamaswap" in the host's feature list: strata contributes models to that router,
        it does not own a listener.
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
