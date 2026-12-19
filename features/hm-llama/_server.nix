# The inference-server half of hm-llama: the llama.cpp closure, the runner that renders one
# models.json entry into `llama serve`, and the unit llama-swap stops. Options are declared in
# ./home.nix; a model is a userspace file (~/.config/llama/models.json) and the runner rewrites
# nothing in it -- the GGUF paths are the entry's own.
#
# The server runs as llama-server@<name>.service, not as llama-swap's direct child: a unit gives each
# model its own journal, a cgroup systemd can kill, and a restart that recovers a hang without the
# router knowing. llama-swap fork/execs cmd and watches that child, so cmd is the keep program in
# ./_router.nix (start the unit, hold the child open for its lifetime) and cmdStop stops the unit --
# llama-swap does not run cmdStop on SIGTERM, so the unit is bound to the router's own lifetime.
#
# --port is this feature's unless the entry names one: llama-swap serves one model at a time, so a
# fixed port is the simpler contract than llama-swap's per-model assignment. An entry's --port wins,
# and the proxy is aimed at whichever port the entry ends up carrying -- ./_router.nix applies the
# same rule, and the two have to agree.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ccacheLib,
  ...
}: let
  cfg = config.features.llama;
  router = config.features.llamaswap;

  # The unstable set carries the llama.cpp that reads these GGUFs (MTP drafting, unified KV); the
  # stable one is years behind. Vulkan needs no driver stack in the derivation: libvulkan comes from
  # nixpkgs as a runtime dependency and the ICD is the host's own, so nothing here is nixGL-wrapped.
  # hm-strata's engine still builds on ROCm from the host set, so the two servers use different backends.
  server = pkgs.callPackage ./_package.nix {
    llama-cpp = pkgs.unstable.llama-cpp;
    inherit ccacheLib;
  };

  # The unit's main process: models.json rendered into `llama serve` for this instance. The --port
  # rule is the writer's, restated here because the fragment's cmd names the keep program, not the
  # server -- the entry's own --port wins, and it is dropped from the args so llama.cpp does not see
  # the flag twice.
  serverRunner = pkgs.writeShellApplication {
    name = "llama-server-run";
    runtimeInputs = [pkgs.jq];
    text = ''
      file="''${LLAMA_MODELS_FILE:-${lib.escapeShellArg cfg.modelsFile}}"
      name="''${1:?the model name is the unit instance}"
      mapfile -t args < <(jq -r --arg n "$name" '.models[$n].args[]? // empty' "$file")
      if [ "''${#args[@]}" -eq 0 ]; then
        echo "llama: no entry for $name in $file" >&2
        exit 1
      fi

      port=${toString cfg.serverPort}
      kept=()
      skip=0
      for a in "''${args[@]}"; do
        if [ "$skip" = 1 ]; then port="$a"; skip=0; continue; fi
        if [ "$a" = "--port" ]; then skip=1; continue; fi
        kept+=("$a")
      done

      exec ${lib.getExe server} serve --port "$port" "''${kept[@]}"
    '';
  };
in {
  # Declaring an option means the module system wants the config explicit, not bare on the top
  # level. llama-swap itself belongs to hm-llamaswap, not here.
  config.home.packages = [server] ++ lib.optionals cfg.router.enable [serverRunner];

  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "llama-server";
    description = "llama.cpp server";
    exe = lib.getExe serverRunner;
    inherit router;
    # The driver path is baked into the wrapped binaries by ./_package.nix, so the unit carries no
    # Environment of its own -- one source for it, and a shell run gets it too. llama.cpp's mlock is
    # opt-in (--mlock), so this one does not ask for LimitMEMLOCK.
    memlock = false;
    env = [];
  });
}
