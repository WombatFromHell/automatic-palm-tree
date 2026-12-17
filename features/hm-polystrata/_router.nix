# The router half of hm-polystrata: polystrata *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# A model is a run config, not a Nix entry: every <name>.json under ~/.config/polystrata (the
# scripts resolve it at run time, POLYSTRATA_CONFIG_DIR overriding) is routed, plus the names
# runConfigs ships, which only Nix can know at eval. The name is the llama-swap id, the
# polystrata-server@ instance and the run config file name, so one string is the whole entry.
#
# The list is written at run time into the router's fragment dir as polystrata.yaml, because the
# run configs are userspace files eval cannot see. llama-swap merges that file with the config
# eval renders; only `models` is contributed, since two sources setting the same top-level scalar
# is a merge error.
#
# llama-swap execs cmd as program+args and never through a shell (it splits the string and
# fork/execs the first token), so the start-and-stay-alive steps are routerKeep below: cmd is that
# program plus the name, and it holds llama-swap's process open for the engine's whole lifetime.
# Both cmd and cmdStop are absolute store paths -- llama-swap inherits the unit's PATH, and a bare
# name there would depend on it. cmdStop is what frees the GPU; llama-swap does not run it on
# SIGTERM, so polystrata-server@ is BindsTo llama-swap.service (see ./_server.nix). An idle model
# is unloaded by its own ttl; a hung engine is recovered by `systemctl --user restart
# polystrata-server@<model>.service`, which llama-swap does not have to know about.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.polystrata;
  router = config.features.llamaswap;

  # The program llama-swap runs as cmd, inlined because it is three lines: llama-swap fork/execs
  # cmd, so these steps cannot be shell syntax in the fragment. runtimeInputs puts systemctl on the
  # PATH it generates.
  routerKeep = pkgs.writeShellApplication {
    name = "polystrata-router-keep";
    runtimeInputs = [pkgs.systemd];
    text = ''
      unit="polystrata-server@$1.service"
      systemctl --user start "$unit"
      while systemctl --user is-active -q "$unit"; do sleep 1; done
    '';
  };

  # The run configs sit beside models.json and *.shared-settings.json, which are not models (the
  # Terminal's own monitor reads them from a config folder), and the name is the file stem, so it
  # is also the unit instance and the config the wrapper opens.
  fragmentWriter = pkgs.writeShellApplication {
    name = "polystrata-router-config";
    runtimeInputs = [pkgs.jq];
    text = ''
      dir="''${XDG_CONFIG_HOME:-$HOME/.config}/${router.fragmentDir}"
      out="$dir/polystrata.yaml"
      mkdir -p "$dir"
      shopt -s nullglob
      names=()
      fileargs=()
      config_dir="''${POLYSTRATA_CONFIG_DIR:-$HOME/.config/polystrata}"
      for f in "$config_dir"/*.json; do
        case "$f" in *.shared-settings.json|models.json) continue ;; esac
        base="''${f##*/}"
        name="''${base%.json}"
        names+=("$name")
        # A file that does not parse keeps its name with empty args, so one broken run config
        # fails only its own model at load time -- never the whole fragment.
        fileargs+=("$(jq -cn --arg n "$name" --slurpfile c "$f" '{($n): ($c[0].args // [])}' || jq -cn --arg n "$name" '{($n): []}')")
      done
      fileargsJson=$(printf '%s\n' "''${fileargs[@]}" | jq -cs 'add // {}')
      # The names Nix knows at eval, shell-quoted so a name containing a quote cannot break the
      # script; jq sees both kinds as positional args.
      names+=(${lib.concatMapStringsSep " " lib.escapeShellArg (builtins.attrNames cfg.runConfigs)})
      # A dotfile in the same dir, so neither the merge nor the watcher picks up a half-written
      # fragment: both filter on the .yml/.yaml suffix.
      tmp=$(mktemp "$dir/.polystrata.XXXXXX")
      # shortcut: ctx parses only the space form of --max-context; a `=`-spelled flag is
      # missed and degrades to omission, never wrong data.
      jq -n --arg keep ${lib.escapeShellArg (lib.getExe routerKeep)} \
        --arg stop ${lib.escapeShellArg "${pkgs.systemd}/bin/systemctl"} \
        --arg proxy "http://${cfg.bindAddress}:${toString cfg.serverPort}" \
        --argjson ttl ${toString cfg.router.ttl} \
        --argjson nixargs ${lib.escapeShellArg (builtins.toJSON (lib.mapAttrs (_: c: c.args or []) cfg.runConfigs))} \
        --argjson fileargs "$fileargsJson" \
        'def ctx($a):
          ((([$a | to_entries[] | select(.value == "--max-context") | .key + 1]
             | last) // null) as $i
           | (if $i == null then null else $a[$i] end | tonumber? // null) as $c
           | if ($c | type) == "number" and $c > 0 and ($c == ($c | floor))
             then {capabilities: {context: $c}} else {} end);
         {models: ($ARGS.positional | unique | map(. as $name | {key: $name, value: ({
           cmd: $keep + " " + .,
           cmdStop: $stop + " --user stop polystrata-server@" + . + ".service",
           proxy: $proxy,
           ttl: $ttl
          } + ctx($fileargs[$name] // $nixargs[$name] // []))}) | from_entries)}' > "$tmp" --args "''${names[@]}"
      # Only rewrite when the list changed. llama-swap reloads on every modify of a file it watches,
      # and a reload unloads the model that is serving, so rewriting the same list would kill an
      # in-flight request.
      if ! cmp -s "$tmp" "$out"; then
        mv -f "$tmp" "$out"
      else
        rm -f "$tmp"
      fi
    '';
  };
in {
  config = {
    # The generator is on PATH so a refresh is a command, not a restart.
    home.packages = lib.optionals cfg.router.enable [routerKeep fragmentWriter];
    # Exported so suites and smoke.sh can run the writer without installing it.
    features.polystrata.fragmentWriter = fragmentWriter;

    systemd.user.services.polystrata-router-refresh = lib.mkIf cfg.router.enable {
      Unit.Description = "Regenerate polystrata's llama-swap fragment from the run configs";
      # Fragments persist under the config dir, but they go stale while the router is down: the
      # refresh must run before llama-swap reads the merge, and it comes back whenever the router
      # does.
      Install.WantedBy = ["llama-swap.service"];
      Unit.Before = ["llama-swap.service"];
      Service = {
        Type = "oneshot";
        ExecStart = "${lib.getExe fragmentWriter}";
      };
    };

    systemd.user.paths.polystrata-router-config = lib.mkIf cfg.router.enable {
      Unit.Description = "Watch PolyStrata's run configs for new models";
      Install.WantedBy = ["default.target"];
      Path = {
        # The directory, not a glob: PathExistsGlob re-checks the glob after every trigger, so a
        # directory that already holds configs restarts the refresh until the start limit fails
        # the path unit. PathModified fires on create and modify and does not re-check.
        PathModified = "%h/.config/polystrata";
        Unit = "polystrata-router-refresh.service";
      };
    };

    # polystrata contributes models to a router it does not own, so a host that lists only
    # hm-polystrata has models nothing renders -- a config error, not a silently missing router.
    assertions = lib.mkIf cfg.router.enable [
      {
        assertion = router.active;
        message = ''
          features.polystrata.router.enable needs "hm-llamaswap" in the host's feature list:
          polystrata contributes models to the router, and nothing renders them without it.
        '';
      }
    ];
  };
}
