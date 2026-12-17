# The router half of hm-llama: llama.cpp *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# A model is a userspace file, not a Nix entry: ~/.config/llama/models.json names every GGUF this
# host routes. The writer reads it and drops `models` into the router's fragment dir, so adding a
# model is a file and no rebuild. Only `models` is contributed: two sources setting the same
# top-level scalar is a llama-swap merge error, so healthCheckTimeout and globalTTL stay the
# router's.
#
# An entry carries llama.cpp's serve arguments, not a command line: the writer prepends the server's
# store path and llama.cpp's `serve` subcommand (`llama` is a dispatcher, so `llama --port ...` exits
# with "unknown command '--port'"), and a bare `llama-server` in a userspace file would depend on the
# unit's PATH, which does not carry the home profile.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.llama;
  router = config.features.llamaswap;

  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "llama-router-keep";
    unit = "llama-server@";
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
  wiring = inferenceRouter.mkRouterWiring {
    name = "llama";
    refreshDescription = "Regenerate llama's llama-swap fragment from models.json";
    watchDescription = "Watch models.json for new GGUFs";
    watchDir = "${config.home.homeDirectory}/.config/llama";
    execStart = lib.getExe fragmentWriter;
  };
in {
  config = {
    # The writer is on PATH so a refresh is a command rather than a restart.
    home.packages = lib.optionals cfg.router.enable [routerKeep fragmentWriter];

    # Exported so suites and smoke.sh can run the writer without installing it.
    features.llama.fragmentWriter = fragmentWriter;

    systemd.user.services = lib.mkIf cfg.router.enable wiring.services;

    systemd.user.paths = lib.mkIf cfg.router.enable wiring.paths;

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
