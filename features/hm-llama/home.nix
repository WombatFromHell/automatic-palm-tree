# 'hm-llama': llama.cpp's server on the card through Vulkan (./_package.nix), as a backend of the
# shared llama-swap router (features/hm-llamaswap), which loads a model on request and unloads it
# when idle so one 16 GB card can hold several GGUFs.
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile -> "hm-llama"), like
# every other feature. Registering with the router is a further opt-in: router.enable ships the
# writer, the units and the refresh, mirroring hm-strata's router half.
#
# A model is a userspace file, not a Nix entry: ~/.config/llama/models.json names every GGUF this
# host routes. The writer below reads it and drops `models` into the router's fragment dir, so
# adding a model is a file and no rebuild -- the same shape hm-strata's router half uses for
# Strata's run configs. Only `models` is contributed: two sources setting the same top-level
# scalar is a llama-swap merge error, so healthCheckTimeout and globalTTL stay the router's.
#
# An entry carries llama.cpp's serve arguments, not a command line: the writer prepends the server's
# store path and llama.cpp's `serve` subcommand (`llama` is a dispatcher, so `llama --port ...` exits
# with "unknown command '--port'"), and a bare `llama-server` in a userspace file would depend on the
# unit's PATH, which does not carry the home profile.
#
# The server runs as llama-server@<name>.service, not as llama-swap's direct child: a unit gives each
# model its own journal, a cgroup systemd can kill, and a restart that recovers a hang without the
# router knowing. llama-swap fork/execs cmd and watches that child, so cmd is the keep program below
# (start the unit, hold the child open for its lifetime) and cmdStop stops the unit -- llama-swap does
# not run cmdStop on SIGTERM, so the unit is PartOf llama-swap.service. Same shape as hm-strata's
# strata-server@.
#
# --port is this feature's unless the entry names one: llama-swap serves one model at a time, so a
# fixed port is the simpler contract than llama-swap's per-model assignment. An entry's --port wins,
# and the proxy is aimed at whichever port the entry ends up carrying -- the runner applies the same
# rule, and the two have to agree.
{
  lib,
  config,
  pkgs,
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
  };

  # llama-swap fork/execs cmd and watches that child, so a program that starts a unit and exits reads
  # as "upstream command exited prematurely". This holds the child open for the unit's lifetime, the
  # way hm-strata's routerKeep does; runtimeInputs puts systemctl on the PATH it generates.
  routerKeep = pkgs.writeShellApplication {
    name = "llama-router-keep";
    runtimeInputs = [pkgs.systemd];
    text = ''
      unit="llama-server@$1.service"
      systemctl --user start "$unit"
      while systemctl --user is-active -q "$unit"; do sleep 1; done
    '';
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
  # Reads the userspace file and writes the router's fragment for it. `models` only, and only
  # rewritten when it changed: llama-swap reloads on every modify of a file it watches, and a
  # reload unloads the model that is serving.
  fragmentWriter = pkgs.writeShellApplication {
    name = "llama-router-config";
    runtimeInputs = [pkgs.jq];
    text = ''
      dir="''${XDG_CONFIG_HOME:-$HOME/.config}/${router.fragmentDir}"
      out="$dir/llama.yaml"
      # The unit passes nothing; an explicit file is for a run against a different models.json.
      file="''${1:-${lib.escapeShellArg cfg.modelsFile}}"
      mkdir -p "$dir"

      # No file, no llama entries: the fragment goes away rather than leaving models that name a
      # GGUF the host no longer has.
      if [ ! -f "$file" ]; then rm -f "$out"; exit 0; fi

      # A dotfile in the same dir, so neither the merge nor the watcher picks up a half-written
      # fragment: both filter on the .yml/.yaml suffix.
      tmp=$(mktemp "$dir/.llama.XXXXXX")
      # shortcut: ctxof parses only the space form; upgrade if a host config ever spells the
      # flag with `=`, where a miss degrades to omission rather than wrong data.
      jq -n --slurpfile models "$file" \
        --arg keep ${lib.escapeShellArg (lib.getExe routerKeep)} \
        --arg stop ${lib.escapeShellArg "${pkgs.systemd}/bin/systemctl"} \
        --arg bind ${lib.escapeShellArg router.bindAddress} \
        --argjson port ${toString cfg.serverPort} \
        'def ctxof($a):
          ((([$a | to_entries[] | select(.value == "--ctx-size" or .value == "-c") | .key + 1]
             | last) // null) as $i
           | (if $i == null then null else $a[$i] end | tonumber? // null) as $c
           | if ($c | type) == "number" and $c > 0 and ($c == ($c | floor))
             then {capabilities: {context: $c}} else {} end);
         {models: (($models[0].models // {}) | to_entries
          | map(.key as $k | {key: $k, value: (.value
            | (.args // []) as $args
            | ($args | index("--port")) as $i
            | (if $i != null then ($args[$i + 1] | tonumber) else $port end) as $p
            | {cmd: $keep + " " + $k,
              cmdStop: $stop + " --user stop llama-server@" + $k + ".service",
              proxy: "http://" + $bind + ":" + ($p | tostring)}
            + (if .ttl != null then {ttl: .ttl} else {} end)
            + (ctxof($args))
          )}) | from_entries)}' > "$tmp"

      # Rewrite only when something other than capabilities changed -- the name list, cmd, proxy
      # or ttl. A capabilities-only edit (a models.json ctx-size) must not rewrite: any rewrite
      # reloads the router, and a reload stops the model that is serving. Capabilities self-heal
      # on the next rewrite.
      nocaps() { jq -c '(.models // {}) | with_entries(.value |= del(.capabilities))' "$1"; }
      if [ "$(nocaps "$tmp")" = "$(nocaps "$out" 2>/dev/null || echo '{}')" ]; then
        rm -f "$tmp"
      else
        mv -f "$tmp" "$out"
      fi
    '';
  };
in {
  options.features.llama = {
    modelsFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.config/llama/models.json";
      description = ''
        The userspace file naming this host's GGUFs. Each entry is llama.cpp's serve arguments
        (`args`) and an optional `ttl`; adding a model is a file here, not a Nix edit. Absent means
        this feature contributes no models.
      '';
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 9933;
      description = ''
        Port llama-server listens on when an entry names no --port of its own. llama-swap fronts
        this port, so clients never talk to it; an entry's --port overrides it.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of llama-server, which loads a model on request and unloads it when
        idle. Needs "hm-llamaswap" in the host's feature list: llama contributes models to that
        router, it does not own a listener.
      '';
    };

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders llama's fragment into the llama-swap store.";
    };
  };

  config = {
    # The server is on PATH for a shell run, and the writer is on PATH so a refresh is a command
    # rather than a restart. llama-swap itself belongs to hm-llamaswap, not here.
    home.packages = [server] ++ lib.optionals cfg.router.enable [fragmentWriter routerKeep serverRunner];

    # Exported so suites and smoke.sh can run the writer without installing it.
    features.llama.fragmentWriter = fragmentWriter;

    # Assigned as one set: hm's service-name pattern does not accept `@`, so a path assignment for
    # the template unit is refused.
    systemd.user.services = lib.mkIf cfg.router.enable {
      llama-router-refresh = {
        Unit.Description = "Regenerate llama's llama-swap fragment from models.json";
        # Fragments persist under the config dir, but they go stale while the router is down (a
        # models.json edit, a new GGUF): the refresh must run before llama-swap reads the merge,
        # and it comes back whenever the router does.
        Install.WantedBy = ["llama-swap.service"];
        Unit.Before = ["llama-swap.service"];
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe fragmentWriter}";
        };
      };

      # One instance per model, started and stopped by llama-swap through the keep program. No Install:
      # enabling a template on default.target would run it with an empty %i.
      "llama-server@" = {
        Unit.Description = "llama.cpp server (%i)";
        Service = {
          # The driver path is baked into the wrapped binaries by ./_package.nix, so the unit carries
          # no Environment of its own -- one source for it, and a shell run gets it too.
          ExecStart = "${lib.getExe serverRunner} %i";
          # Type=simple, so systemd times nothing between start and active: a GGUF read that takes
          # minutes is not killed by the 90 s start timeout.
          TimeoutStartSec = 0;
          # SIGTERM then SIGKILL, control-group taking the server's children too, so a hung server is
          # recoverable with `systemctl --user restart llama-server@<model>.service`.
          TimeoutStopSec = 20;
          KillMode = "control-group";
          # llama-swap does not run cmdStop on SIGTERM, so a router stop or a home-manager switch would
          # otherwise leave this server holding VRAM.
          PartOf = lib.mkIf router.active ["llama-swap.service"];
        };
      };
    };

    systemd.user.paths.llama-router-config = lib.mkIf cfg.router.enable {
      Unit.Description = "Watch models.json for new GGUFs";
      Install.WantedBy = ["default.target"];
      Path = {
        # The directory, not the file: PathModified fires on create and modify, so a host that
        # adds models.json later gets its models without a rebuild.
        PathModified = "${config.home.homeDirectory}/.config/llama";
        Unit = "llama-router-refresh.service";
      };
    };

    # hm-llama contributes models to a router it does not own, so a host that enables the router
    # without listing hm-llamaswap has models nothing renders -- a config error, not a silently
    # missing router.
    assertions = lib.mkIf cfg.router.enable [
      {
        assertion = router.active;
        message = ''
          "hm-llama" needs "hm-llamaswap" in the host's feature list: llama entries are contributed
          to the router, and nothing renders them without it.
        '';
      }
    ];
  };
}
