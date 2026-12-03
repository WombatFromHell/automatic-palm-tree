# The inference-server half of hm-strata: the engine derivation, the Python the Terminal needs,
# the wrapper that starts one model, and the unit llama-swap starts and stops. Options are declared
# in ./home.nix; the run config a model uses is userspace (<name>.json under configDir), and only
# its `exe` is rewritten here because the engine is a store path.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.strata;

  # gpuTargets is not a package-set member: it is the card, so the host names it and this module
  # hands it over. callPackage supplies the rest (tackPins, rocmPackages, cmake, ninja).
  engine = pkgs.callPackage ./_package.nix {inherit (cfg) gpuTargets;};

  # The Terminal is not shipped here (see ./home.nix), so the Python it needs is what this feature
  # builds. requirements.txt names these; the versions come from nixpkgs.
  pythonEnv = pkgs.python3.withPackages (ps: with ps; [
    numpy
    jinja2
    regex
    pyyaml
    tqdm
    requests
    pillow
    psutil
  ]);

  # The unit's settings reach the script through Environment, so nothing is baked into its text.
  strataServer = pkgs.writeShellApplication {
    name = "strata-server";
    runtimeInputs = [pythonEnv pkgs.jq];
    text = builtins.readFile ./strata-server.sh;
  };
in {
  # Declaring an option means the module system wants the config explicit, not bare on the top
  # level. The engine ships no Terminal, so GGUF pulls for --loop-model happen from the shell.
  config.home.packages = [engine pkgs.unstable.huggingface-cli]
    ++ lib.optionals cfg.router.enable [strataServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable {
    # One instance per model, started and stopped by llama-swap. No Install: enabling a template
    # on default.target would run it with an empty %i.
    "strata-server@.service" = {
      Unit.Description = "PolyStrata inference server (%i)";
      Service = {
        Environment = [
          "STRATA_ENGINE=${engine}/bin/strata"
          "STRATA_CONFIG_DIR=${cfg.configDir}"
          "STRATA_DATA_DIR=${cfg.dataDir}"
          "STRATA_HOST=${cfg.bindAddress}"
          "STRATA_PORT=${toString cfg.serverPort}"
        ];
        ExecStart = "${lib.getExe strataServer} %i";
        # A model read from a slow disk legitimately needs ~15 min (server.py's READY_CEILING),
        # so systemd's 90 s start timeout would kill a healthy load.
        TimeoutStartSec = 0;
        # A hung engine gets SIGTERM, then SIGKILL; control-group takes the engine child too. So
        # `systemctl --user restart strata-server@<model>.service` recovers a hang without
        # llama-swap knowing anything: the unit keeps serving, or the next request reloads it.
        TimeoutStopSec = 20;
        KillMode = "control-group";
      };
    };
  };
}
