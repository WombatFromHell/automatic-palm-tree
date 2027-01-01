# hm-valinor: Valinor inference engine feature module
#
# Pattern: hm-strata, hm-pyroclast, hm-caldera, hm-polystrata.
# The engine is a prebuilt release asset (tar.gz + .sha256), pinned via .tack.
# Runtime libraries come from the therock-nixos pin (ROCm 10.2.0).
# Router support: per-model systemd units, fragment writer, keeper, watcher.
#
# Port: 9938 (confirmed safe by the user; 9932=strata, 9933=polystrata/llama, 9934=caldera/pyroclast).
#
# Document contract: ~/.config/valinor/<name>.json, {model, port, serveArgs}, radiance pattern.
{
  config,
  lib,
  optLib,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  options.features.valinor = {
    # The GPU interface: HIP architectures to compile the bundled engines for.
    # The release asset ships prebuilt binaries; gpuTargets names the TheRock SDK
    # version and the runtime library set the unit's LD_LIBRARY_PATH carries.
    gpuTargets = optLib.strListOpt ''
      gfx architectures valinor's HIP engines target. One entry here, the RX 9070 XT's
      gfx1201; name more only when the box carries another card.
    '' ["gfx1201"];

    # The port a document that names none listens on, which is also the router's proxy.
    serverPort =
      optLib.intOpt ''
        Port the server listens on, and the port the router's fragment proxies to.
        9938 is safe on this fleet (9932=strata, 9933=polystrata/llama, 9934=caldera/pyroclast).
      ''
      9938;

    # Verbatim tail of the serve argv, untyped: upstream owns the flag semantics.
    extraServeArgs = optLib.strListOpt ''
      Extra arguments appended to the server command, verbatim. Untyped on purpose:
      upstream owns flag semantics, and an untyped list keeps this module from having
      to track a CLI that can change.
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
          llama-swap in front of valinor, which loads the model on request and unloads it
          when idle. Needs "hm-llamaswap" in the host's feature list: valinor contributes
          its model to that router, it does not own a listener.
          On by default: listing both this feature and "hm-llamaswap" implies routing;
          set false to ship the engine without a router.
        ''
        // {default = true;};

      ttl =
        optLib.intOpt ''
          Seconds a model may sit idle before llama-swap unloads it, which runs systemctl
          stop and releases the VRAM. 0 disables unloading.
        ''
        300;
    };

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders valinor's fragment into the llama-swap store.";
    };
  };
}
