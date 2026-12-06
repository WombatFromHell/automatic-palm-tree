# The inference-server half of hm-strata: the engine derivation, the Python its scripts need,
# the wrapper that starts one model, and the unit llama-swap starts and stops. Options are declared
# in ./home.nix; a model's run config is userspace (<name>.json under ~/.config/strata) or runConfigs,
# and the wrapper rewrites only what is a store path: exe and any terminal/ path.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.strata;

  # The engine compiles the EXL3 engines for the named cards: gpuTargets (./home.nix) is the whole
  # GPU interface the derivation takes. callPackage supplies the rest (tackPins, rocmPackages,
  # cmake, ninja, git).
  inherit (cfg) gpuTargets;
  engine = pkgs.callPackage ./_package.nix {inherit gpuTargets pythonEnv;};

  # The scripts the engine ships run from the fork's tree: a word-scan of serve/ + tools/ says the
  # tree imports exactly these (safetensors for the exl3 tools). pyyaml/tqdm are listed in
  # requirements.txt but imported nowhere, so they are dropped; versions come from nixpkgs.
  pythonEnv = pkgs.unstable.python3.withPackages (ps:
    with ps; [
      numpy
      jinja2
      regex
      requests
      pillow
      psutil
      safetensors
    ]);

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  strataServer = pkgs.writeShellApplication {
    name = "strata-server";
    runtimeInputs = [pkgs.jq];
    text = builtins.readFile ./strata-server.sh;
  };
  # PolyStrata writes run configs; runConfigs is the model it has not written one for, shipped as
  # a directory of configs the wrapper falls back to. Nulls are dropped, so an unset field is
  # absent from the JSON rather than null in it.
  fallbackConfigs =
    pkgs.linkFarm "strata-run-configs"
    (lib.mapAttrs' (name: c:
      lib.nameValuePair "${name}.json"
      (builtins.toFile "${name}.json" (builtins.toJSON (lib.filterAttrs (_: v: v != null) c))))
    cfg.runConfigs);
in {
  # Declaring an option means the module system wants the config explicit, not bare on the top
  # level; GGUF pulls for --loop-model happen from the shell, outside the Terminal.
  config.home.packages =
    [engine pkgs.unstable.huggingface-cli]
    ++ lib.optionals cfg.router.enable [strataServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable {
    # One instance per model, started and stopped by llama-swap. No Install: enabling a template
    # on default.target would run it with an empty %i.
    "strata-server@" = {
      Unit.Description = "PolyStrata inference server (%i)";
      Service = {
        Environment = [
          "STRATA_ENGINE=${engine}/bin/strata"
          "STRATA_RUN=${engine}/bin/strata-exl3-run"
          "STRATA_FALLBACK_DIR=${fallbackConfigs}"
          "STRATA_DATA_DIR=${cfg.dataDir}"
          "STRATA_HOST=${cfg.bindAddress}"
          "STRATA_PORT=${toString cfg.serverPort}"
        ];
        ExecStart = "${lib.getExe strataServer} %i";
        # Type=simple, so systemd times nothing between start and active: a model read that takes
        # minutes is not killed by the 90 s start timeout. Kept explicit rather than inherited.
        TimeoutStartSec = 0;
        # A hung engine gets SIGTERM, then SIGKILL; control-group takes the engine child too. So
        # `systemctl --user restart strata-server@<model>.service` recovers a hang without
        # llama-swap knowing anything: the unit keeps serving, or the next request reloads it.
        TimeoutStopSec = 20;
        KillMode = "control-group";
        # llama-swap does not run cmdStop on SIGTERM (verified against the pinned binary), so a
        # router stop or a home-manager switch that restarts it would otherwise leave this engine
        # holding VRAM. Only when the router is on this host: standalone strata has no such unit.
        PartOf = lib.mkIf config.features.llamaswap.active ["llama-swap.service"];
      };
    };
  };
}
