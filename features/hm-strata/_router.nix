# The router half of hm-strata: llama-swap fronts the inference API and decides when a model is
# loaded, so nothing here starts a server. Options are declared in ./home.nix.
#
# A model is a run config, not a Nix entry: every <name>.json under configDir is routed, plus the
# names runConfigs ships, which only Nix can know at eval. The name is the llama-swap id, the
# strata-server@ instance and the run config file name, so one string is the whole entry. llama-swap
# execs cmd as program+args and never through a shell (it splits the string and fork/execs the first
# token), so the start-and-stay-alive steps are routerKeep below: cmd is that program plus the name,
# and it holds llama-swap's process open for the engine's whole lifetime. cmdStop is what frees the
# GPU; killing only the client would end the systemctl client, not the engine. An idle model is
# unloaded by ttl; a hung engine is recovered by `systemctl --user restart
# strata-server@<model>.service`, which llama-swap does not have to know about.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.strata;

  # The program llama-swap runs as cmd, inlined because it is three lines: llama-swap fork/execs cmd,
  # so these steps cannot be shell syntax in the YAML. runtimeInputs puts systemctl on the PATH it
  # generates.
  routerKeep = pkgs.writeShellApplication {
    name = "strata-router-keep";
    runtimeInputs = [pkgs.systemd];
    text = ''
      unit="strata-server@$1.service"
      systemctl --user start "$unit"
      while systemctl --user is-active -q "$unit"; do sleep 1; done
    '';
  };
  # The llama-swap config is built at run time, not at eval: the run configs are userspace files,
  # so eval cannot list them. It writes JSON into the user's runtime directory (llama-swap's yaml.v3
  # parser accepts JSON, since JSON is a YAML subset) and --watch-config reloads it when the file
  # changes. PolyStrata's *.shared-settings.json sit beside the run configs and are not models, and
  # the name is the file stem, so it is also the unit instance and the config the wrapper opens.
  routerConfig = pkgs.writeShellApplication {
    name = "strata-router-config";
    runtimeInputs = [pkgs.jq];
    text = ''
      out="''${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR must hold the router config}/strata-router.json"
      shopt -s nullglob
      names=()
      for f in ${lib.escapeShellArg cfg.configDir}/*.json; do
        case "$f" in *.shared-settings.json) continue ;; esac
        base="''${f##*/}"
        names+=("''${base%.json}")
      done
      # The names Nix knows at eval, shell-quoted so a name containing a quote cannot break the
      # script; jq sees both kinds as positional args.
      names+=(${lib.concatMapStringsSep " " lib.escapeShellArg (builtins.attrNames cfg.runConfigs)})
      tmp=$(mktemp)
      jq -n --arg proxy "http://${cfg.bindAddress}:${toString cfg.serverPort}" \
        --argjson ttl ${toString cfg.router.ttl} \
        '{models: ($ARGS.positional | unique | map({key: ., value: {
          cmd: "strata-router-keep " + .,
          cmdStop: "systemctl --user stop strata-server@" + . + ".service",
          proxy: $proxy,
          ttl: $ttl
        }}) | from_entries)}' > "$tmp" --args "''${names[@]}"
      # Only rewrite when the list changed. llama-swap reloads on every modify of the file it
      # watches, and a reload unloads the model that is serving, so rewriting the same list would
      # kill an in-flight request -- PolyStrata rewrites run configs while a model is loaded.
      if ! cmp -s "$tmp" "$out"; then
        # Rewrite in place, so --watch-config sees a modify of the file it watches, not a new inode.
        cat "$tmp" > "$out"
      fi
      rm -f "$tmp"
    '';
  };
in {
  # shortcut: pkgs.llama-swap reads go.mod/go.sum from a fetched source (import from derivation), so
  # iets defers the whole eval to standard nix on router hosts; upgrade by vendoring it with an
  # explicit goModules path.
  config = lib.mkIf cfg.router.enable {
    # cmd names the keep script by PATH, so it has to be on PATH, and the generator is on it too so
    # a refresh is a command, not a restart.
    home.packages = [pkgs.llama-swap routerKeep routerConfig];

    systemd.user.services = {
      strata-router = {
        Unit.Description = "llama-swap router in front of PolyStrata";
        Install.WantedBy = ["default.target"];
        Service = {
          # %t is the user's runtime directory, the one the generator writes to; running it first
          # means llama-swap always starts on a config that exists.
          ExecStartPre = "${lib.getExe routerConfig}";
          ExecStart = "${lib.getExe pkgs.llama-swap} --config=%t/strata-router.json --listen=${cfg.bindAddress}:${toString cfg.router.port} --watch-config";
          Restart = "always";
          RestartSec = "5";
          TimeoutStopSec = 10;
        };
      };
      # A new run config is a new model: this regenerates the config and llama-swap reloads the
      # file, so adding a model costs no rebuild and no restart.
      strata-router-refresh = {
        Unit.Description = "Regenerate the llama-swap router config from the run configs";
        Service = {
          Type = "oneshot";
          ExecStart = "${lib.getExe routerConfig}";
        };
      };
    };

    systemd.user.paths = {
      strata-router-config = {
        Unit.Description = "Watch PolyStrata's run configs for new models";
        Install.WantedBy = ["default.target"];
        Path = {
          # The directory, not a glob: PathExistsGlob re-checks the glob after every trigger, so a
          # directory that already holds configs restarts the refresh until the start limit fails
          # the path unit. PathModified fires on create and modify and does not re-check.
          PathModified = cfg.configDir;
          Unit = "strata-router-refresh.service";
        };
      };
    };
  };
}
