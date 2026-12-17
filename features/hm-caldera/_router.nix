# The router half of hm-caldera: caldera *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# A model is a run config, not a Nix entry: every <name>.json under ~/.config/caldera (the wrapper
# resolves it at run time, CALDERA_CONFIG_DIR overriding) is routed, plus the names runConfigs
# ships, which only Nix can know at eval. The name is the llama-swap id, the caldera-server@
# instance and the run config file name, so one string is the whole entry.
#
# The list is written at run time into the router's fragment dir as caldera.yaml, because the run
# configs are userspace files eval cannot see. llama-swap merges that file with the config eval
# renders; only `models` is contributed, since two sources setting the same top-level scalar is a
# merge error.
#
# llama-swap execs cmd as program+args and never through a shell, so the start-and-stay-alive
# steps are routerKeep below: cmd is that program plus the name, and it holds llama-swap's process
# open for the engine's whole lifetime. Both cmd and cmdStop are absolute store paths --
# llama-swap inherits the unit's PATH, and a bare name there would depend on it. cmdStop is what
# frees the GPU; llama-swap does not run it on SIGTERM, so caldera-server@ is BindsTo
# llama-swap.service (see ./_server.nix). An idle model is unloaded by its own ttl; a hung engine
# is recovered by `systemctl --user restart caldera-server@<model>.service`, which llama-swap does
# not have to know about.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.caldera;
  router = config.features.llamaswap;

  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "caldera-router-keep";
    unit = "caldera-server@";
  };

  # The run configs sit in caldera's own config dir, and the name is the file stem, so it is also
  # the unit instance and the config the wrapper opens.
  fragmentWriter = pkgs.writeShellApplication {
    name = "caldera-router-config";
    runtimeInputs = [pkgs.jq];
    text = ''
      dir="''${XDG_CONFIG_HOME:-$HOME/.config}/${router.fragmentDir}"
      out="$dir/caldera.yaml"
      mkdir -p "$dir"
      shopt -s nullglob
      names=()
      fileargs=()
      config_dir="''${CALDERA_CONFIG_DIR:-$HOME/.config/caldera}"
      for f in "$config_dir"/*.json; do
        name="''${f##*/}"
        name="''${name%.json}"
        names+=("$name")
        # A file that does not parse keeps its name with a null document, so one broken run config
        # fails only its own model at load time -- never the whole fragment.
        fileargs+=("$(jq -cn --arg n "$name" --slurpfile c "$f" '{($n): $c[0]}' || jq -cn --arg n "$name" '{($n): null}')")
      done
      fileargsJson=$(printf '%s\n' "''${fileargs[@]}" | jq -cs 'add // {}')
      # The names Nix knows at eval, shell-quoted so a name containing a quote cannot break the
      # script; jq sees both kinds as positional args.
      names+=(${lib.concatMapStringsSep " " lib.escapeShellArg (builtins.attrNames cfg.runConfigs)})
      # A dotfile in the same dir, so neither the merge nor the watcher picks up a half-written
      # fragment: both filter on the .yml/.yaml suffix.
      tmp=$(mktemp "$dir/.caldera.XXXXXX")
      # The context capability is the run config's own "max-context" (the largest across its model
      # entries); a document without one simply omits the capability.
      jq -n --arg keep ${lib.escapeShellArg (lib.getExe routerKeep)} \
        --arg stop ${lib.escapeShellArg "${pkgs.systemd}/bin/systemctl"} \
        --arg proxy "http://${cfg.bindAddress}:${toString cfg.serverPort}" \
        --argjson ttl ${toString cfg.router.ttl} \
        --argjson nixdocs ${lib.escapeShellArg (builtins.toJSON cfg.runConfigs)} \
        --argjson filedocs "$fileargsJson" \
        'def ctx($doc):
           (($doc.models // []) | map(."max-context" // 0) | max) as $c
           | if ($c | type) == "number" and $c > 0
             then {capabilities: {context: $c}} else {} end;
         {models: ($ARGS.positional | unique | map(. as $name | {key: $name, value: ({
           cmd: $keep + " " + .,
           cmdStop: $stop + " --user stop caldera-server@" + . + ".service",
           proxy: $proxy,
           ttl: $ttl
         } + ctx($filedocs[$name] // $nixdocs[$name] // null))}) | from_entries)}' > "$tmp" --args "''${names[@]}"
      # Rewrite only when something other than capabilities changed -- the name list, cmd, proxy
      # or ttl. A capabilities-only edit (a fragment's max-context) must not rewrite: any rewrite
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
  wiring = inferenceRouter.mkRouterWiring {
    name = "caldera";
    refreshDescription = "Regenerate caldera's llama-swap fragment from the run configs";
    watchDescription = "Watch Caldera's run configs for new models";
    watchDir = "%h/.config/caldera";
    execStart = lib.getExe fragmentWriter;
  };
in {
  config = {
    # The generator is on PATH so a refresh is a command, not a restart.
    home.packages = lib.optionals cfg.router.enable [routerKeep fragmentWriter];
    # Exported so suites and smoke.sh can run the writer without installing it.
    features.caldera.fragmentWriter = fragmentWriter;

    systemd.user.services = lib.mkIf cfg.router.enable wiring.services;

    systemd.user.paths = lib.mkIf cfg.router.enable wiring.paths;

    # caldera contributes models to a router it does not own, so a host that lists only hm-caldera
    # has models nothing renders -- a config error, not a silently missing router.
    assertions = lib.mkIf cfg.router.enable [
      {
        assertion = router.active;
        message = ''
          features.caldera.router.enable needs "hm-llamaswap" in the host's feature list:
          caldera contributes models to the router, and nothing renders them without it.
        '';
      }
    ];
  };
}
