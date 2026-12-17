# The inference-server half of hm-polystrata: the engine closure (the prebuilt strata-poly asset
# plus the Terminal tree and its shim), the wrapper that starts one model, and the unit llama-swap
# stops. Options are declared in ./home.nix; a model's run config is userspace
# (<name>.json under ~/.config/polystrata) or runConfigs, and the wrapper rewrites only what is a
# store path: exe and any data/ path.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.polystrata;

  # The engine is the release asset itself: callPackage supplies stdenv, patchelf, makeWrapper,
  # tackPins and the package set. There is no GPU interface here -- the asset covers gfx1200 and
  # gfx1201, so RDNA4 is fixed and nothing is compiled (./_package.nix).
  engine = pkgs.callPackage ./_package.nix {};

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  polystrataServer = pkgs.writeShellApplication {
    name = "polystrata-server";
    runtimeInputs = [pkgs.jq];
    text = builtins.readFile ./polystrata-server.sh;
  };
  # runConfigs is the model this feature has not been given a config for, shipped as a directory
  # of configs the wrapper falls back to. Nulls are dropped, so an unset field is absent from the
  # JSON rather than null in it.
  fallbackConfigs =
    pkgs.linkFarm "polystrata-run-configs"
    (lib.mapAttrs' (name: c:
      lib.nameValuePair "${name}.json"
      (builtins.toFile "${name}.json" (builtins.toJSON (lib.filterAttrs (_: v: v != null) c))))
    cfg.runConfigs);
in {
  # Declaring an option means the module system wants the config explicit, not bare on the top
  # level; pack pulls for --loop-model happen from the shell, outside the Terminal.
  config.home.packages =
    [engine pkgs.unstable.huggingface-cli]
    ++ lib.optionals cfg.router.enable [polystrataServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable {
    # One instance per model, started and stopped by llama-swap. No Install: enabling a template
    # on default.target would run it with an empty %i.
    "polystrata-server@" = {
      Unit = {
        Description = "PolyStrata inference server (%i)";
        # llama-swap does not run cmdStop on SIGTERM (verified against the pinned binary), so any
        # router stop, restart, home-manager switch, or crash would otherwise leave this engine
        # holding VRAM. BindsTo stops this unit whenever llama-swap leaves the active state for
        # any reason (PartOf would miss a crash or a clean self-exit), and propagates restarts
        # too. After orders startup so the bind does not see the router as not-yet-active, and
        # makes this unit stop first on shutdown. Only when the router is on this host:
        # standalone polystrata has no such unit.
        BindsTo = lib.mkIf config.features.llamaswap.active ["llama-swap.service"];
        After = lib.mkIf config.features.llamaswap.active ["llama-swap.service"];
      };
      Service = {
        Environment = [
          "POLYSTRATA_ENGINE=${engine}/bin/strata-poly"
          "POLYSTRATA_RUN=${engine}/bin/polystrata-cli"
          "POLYSTRATA_FALLBACK_DIR=${fallbackConfigs}"
          "POLYSTRATA_DATA_DIR=${cfg.dataDir}"
          "POLYSTRATA_HOST=${cfg.bindAddress}"
          "POLYSTRATA_PORT=${toString cfg.serverPort}"
        ];
        ExecStart = "${lib.getExe polystrataServer} %i";
        # The pin holds resident weights past the ulimit, and this root has none; without this a
        # pinned pack fails to lock and the engine falls back to CPU weights.
        LimitMEMLOCK = "infinity";
        # Type=simple, so systemd times nothing between start and active: a model read that takes
        # minutes is not killed by the 90 s start timeout. Kept explicit rather than inherited.
        TimeoutStartSec = 0;
        # A hung engine gets SIGTERM, then SIGKILL; control-group takes the engine child too. So
        # `systemctl --user restart polystrata-server@<model>.service` recovers a hang without
        # llama-swap knowing anything: the unit keeps serving, or the next request reloads it.
        TimeoutStopSec = 20;
        KillMode = "control-group";
      };
    };
  };
}