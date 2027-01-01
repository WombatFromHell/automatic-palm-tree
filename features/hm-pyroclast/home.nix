# 'hm-pyroclast': pyroclast serving NemoChonk/Qwen4 packs on one AMD card, beside 'hm-radiance',
# 'hm-strata', 'hm-polystrata' and 'hm-caldera'. Opt-in through the host feature list, like every
# other feature -- the feature list is the gate, no extra enable flag. One process per routed
# model: the router's entry for a name starts pyroclast-server@<name>, which serves the document
# ~/.config/pyroclast/<name>.json names and nothing else.
#
# The engine is built from source against TheRock (see ./_package.nix). A model is a userspace
# document, not an option -- the radiance pattern: pyroclast takes --model on argv and defines no
# config format of its own, so the document {model, port, serveArgs} is this repo's, and the fragment writer
# scans the config dir at run time.
#
# Pin requirements (.tack/pins.toml): one pin, `pyroclast` (github:AlienTekOrigin/Pyroclast,
# frozen at a tag).
{
  config,
  lib,
  optLib,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  options.features.pyroclast = {
    # The GPU interface of the build in one option: the code objects the engine is compiled for.
    gpuTargets = optLib.strListOpt ''
      gfx architectures pyroclast is compiled for. One entry here, the RX 9070 XT's gfx1201;
      name more only when the box carries another card. An empty list is refused, because
      HIP is the only backend this feature ships.
    '' ["gfx1201"];

    # The port a document that names none listens on, which is also the router's proxy.
    # pyroclast's upstream default is a second listener ("8083,8082"); this feature passes one
    # port, so the fragment's proxy is never a guess. extraServeArgs can restore the second if a
    # host wants it.
    serverPort =
      optLib.intOpt ''
        Port the server listens on, and the port the router's fragment proxies to. pyroclast's own
        default is a list ("8083,8082"); this feature passes exactly one port so the fragment and
        the listener cannot drift.
      ''
      9934;

    # pyroclast mmaps its weights and asks the kernel for huge pages when it can get them
    # (madvise, >= 2 GiB); it warns and continues when it cannot. This hint sets the ask -- the
    # unit does not gate it, because pyroclast's own check at start is the authority.
    hugepages = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Set PYROCLAST_HUGEPAGES=1, asking pyroclast to madvise huge pages for its weight arena.
        pyroclast checks the arena size itself at start and warns-and-continues when the ask
        cannot be met, so this is a hint, not a gate.
      '';
    };

    # Verbatim tail of the serve argv, untyped: upstream owns the flag semantics, the module owns
    # --model/--port and the lifecycle. A list, not freeform, so a typo is an eval error. Sampling
    # defaults (--temp, --top-k, ...), --ctx and the rest all travel through here.
    # Per-instance engine flags (a model's side table, e.g. Qwen4's --ple) go in the document's
    # .serveArgs, which the wrapper appends verbatim before this tail.
    extraServeArgs = optLib.strListOpt ''
      Extra arguments appended to `pyroclast serve`, verbatim. Untyped on purpose: upstream owns
      flag semantics, and an untyped list keeps this module from having to track a CLI that can
      change.
    '' [];

    maxTokens = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      default = null;
      description = ''
        Default maximum output tokens for routed models that do not set `maxTokens` in their
        document. When null, the fragment writer derives 25% of the model's context window
        (131072 -> 32768); a document `maxTokens` still overrides this option per model.
      '';
    };

    router = {
      enable =
        lib.mkEnableOption ''
          llama-swap in front of pyroclast, which loads the model on request and unloads it when
          idle. Needs "hm-llamaswap" in the host's feature list: pyroclast contributes its model to
          that router, it does not own a listener.
          On by default: listing both this feature and "hm-llamaswap" implies routing;
          set false to ship the engine without a router.
        ''
        // {default = true;};

      ttl =
        optLib.intOpt ''
          Seconds a model may sit idle before llama-swap unloads it, which runs systemctl stop and
          releases the VRAM. 0 disables unloading.
        ''
        300;
    };

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders pyroclast's fragment into the llama-swap store.";
    };
  };
}
