# The inference-server half of hm-caldera: the engine closure (./_package.nix), the wrapper that
# starts one model, and the unit llama-swap stops. Options are declared in ./home.nix; a model's
# run config is userspace (<name>.json under ~/.config/caldera) or runConfigs, and the wrapper
# passes it through untouched -- caldera reads its own JSON shape natively (--config), so there is
# no store-path field to rewrite.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.caldera;
  inherit (cfg) gpuTargets;

  # The engine compiles for the named cards: gpuTargets (./home.nix) is the whole interface.
  engine = pkgs.callPackage ./_package.nix {inherit gpuTargets;};

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  calderaServer = pkgs.writeShellApplication {
    name = "caldera-server";
    text = builtins.readFile ./caldera-server.sh;
  };

  # runConfigs is the model this feature has not been given a config for, shipped as a directory
  # of documents the wrapper falls back to. The value is caldera's own JSON shape, verbatim.
  fallbackConfigs =
    pkgs.linkFarm "caldera-run-configs"
    (lib.mapAttrs' (name: c:
      lib.nameValuePair "${name}.json" (builtins.toFile "${name}.json" (builtins.toJSON c)))
    cfg.runConfigs);
in {
  config.home.packages =
    [engine]
    ++ lib.optionals cfg.router.enable [calderaServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable {
    # One instance per model, started and stopped by llama-swap. No Install: enabling a template
    # on default.target would run it with an empty %i.
    "caldera-server@" = {
      Unit = {
        Description = "Caldera inference server (%i)";
        # llama-swap does not run cmdStop on SIGTERM (verified against the pinned binary), so any
        # router stop, restart, home-manager switch, or crash would otherwise leave this engine
        # holding VRAM. BindsTo stops this unit whenever llama-swap leaves the active state for
        # any reason, and propagates restarts too. After orders startup so the bind does not see
        # the router as not-yet-active, and makes this unit stop first on shutdown. Only when the
        # router is on this host: standalone caldera has no such unit.
        BindsTo = lib.mkIf config.features.llamaswap.active ["llama-swap.service"];
        After = lib.mkIf config.features.llamaswap.active ["llama-swap.service"];
      };
      Service = {
        Environment = [
          "CALDERA_RUN=${engine}/bin/caldera-serve"
          "CALDERA_FALLBACK_DIR=${fallbackConfigs}"
          "CALDERA_HOST=${cfg.bindAddress}"
          "CALDERA_PORT=${toString cfg.serverPort}"
        ];
        ExecStart = "${lib.getExe calderaServer} %i";
        # basalt mlocks resident/pinned weights (src/platform/memory.cpp); without this a pinned
        # pack fails to lock and the engine falls back to slower paths.
        LimitMEMLOCK = "infinity";
        # Type=simple, so systemd times nothing between start and active: a model read that takes
        # minutes is not killed by the 90 s start timeout. Kept explicit rather than inherited.
        TimeoutStartSec = 0;
        # A hung engine gets SIGTERM (the server QUITs its engine child, serve/server.py), then
        # SIGKILL; control-group takes any engine child too. So `systemctl --user restart
        # caldera-server@<model>.service` recovers a hang without llama-swap knowing anything.
        TimeoutStopSec = 20;
        KillMode = "control-group";
      };
    };
  };
}
