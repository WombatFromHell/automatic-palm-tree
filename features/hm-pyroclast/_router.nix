# The router half of hm-pyroclast: pyroclast *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# The fragment is rendered at run time from the config dir: every ~/.config/pyroclast/<name>.json
# is one routed model, named after the llama-swap id, the unit instance and the file stem, so the
# keeper, the stop command, the proxy and the ttl are all derived from the document. The fragment
# file is named after the feature, which is how hm-llamaswap's inferred allowlist keeps it.
#
# llama-swap execs cmd as program+args and never through a shell, so cmd is routerKeep plus the
# instance name: it holds llama-swap's process open for the engine's whole lifetime (see
# lib/inference-router.nix). Both cmd and cmdStop are absolute store paths -- llama-swap inherits
# the unit's PATH, and a bare name there would depend on it.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.pyroclast;
  router = config.features.llamaswap;

  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "pyroclast-router-keep";
    unit = "pyroclast-server@";
  };

  # One document, one entry; a bad document is logged and skipped, never fatal -- the router keeps
  # serving the models it has. Rewrite only when the rendered fragment differs from what is on
  # disk, so a refresh that changes nothing never reloads the router -- and a reload stops the
  # model that is serving. The dotfile dance keeps a half-written fragment out of the merge and
  # the watcher. JSON is a YAML subset and llama-swap's parser reads it.
  fragmentWriter = pkgs.writeShellApplication {
    name = "pyroclast-router-config";
    text = ''
      base="''${XDG_CONFIG_HOME:-$HOME/.config}"
      exec ${pkgs.python3}/bin/python3 - "$base/${router.fragmentDir}" <<'PY'
      import json, os, pathlib, sys

      fragment_dir = pathlib.Path(sys.argv[1])
      cfg_dir = fragment_dir.parent / "pyroclast"
      out = fragment_dir / "pyroclast.yaml"

      keep = "${lib.getExe routerKeep}"
      systemctl = "${pkgs.systemd}/bin/systemctl"
      ttl = ${toString cfg.router.ttl}
      default_port = ${toString cfg.serverPort}

      entries = {}
      for f in sorted(cfg_dir.glob("*.json")):
          try:
              doc = json.loads(f.read_text())
          except Exception as e:
              print("pyroclast-router-config: %s: %s" % (f.name, e), file=sys.stderr)
              continue
          model = doc.get("model") if isinstance(doc, dict) else None
          if not isinstance(model, str) or not model:
              print("pyroclast-router-config: %s: no usable .model" % f.name, file=sys.stderr)
              continue
          port = doc.get("port")
          # The port rule the wrapper runs, verbatim: a positive int overrides the default,
          # anything else is the default, so the fragment's proxy and the listener cannot drift.
          if not (isinstance(port, int) and not isinstance(port, bool) and port > 0):
              port = default_port
          entries[f.stem] = {
              "cmd": "%s %s" % (keep, f.stem),
              "cmdStop": "%s --user stop pyroclast-server@%s.service" % (systemctl, f.stem),
              "proxy": "http://127.0.0.1:%s" % port,
              "ttl": ttl,
          }

      fragment = json.dumps({"models": entries}, sort_keys=True)
      old = out.read_text() if out.exists() else ""
      if fragment == old:
          sys.exit(0)
      fragment_dir.mkdir(parents=True, exist_ok=True)
      tmp = fragment_dir / (".pyroclast.%d.yaml" % os.getpid())
      tmp.write_text(fragment)
      tmp.replace(out)
      PY
    '';
  };

  # The config dir is real now: documents land in it by hand (SETUP.md), and the watcher refreshes
  # the fragment when they change. The writer is idempotent, so an accidental trigger costs
  # nothing.
  wiring = inferenceRouter.mkRouterWiring {
    name = "pyroclast";
    refreshDescription = "Render pyroclast's llama-swap fragment";
    watchDescription = "Watch pyroclast's config dir for new models";
    watchDir = "%h/.config/pyroclast";
    execStart = lib.getExe fragmentWriter;
  };
in {
  config = {
    home.packages = lib.optionals cfg.router.enable [routerKeep fragmentWriter];
    features.pyroclast.fragmentWriter = fragmentWriter;

    systemd.user.services = lib.mkIf cfg.router.enable wiring.services;
    systemd.user.paths = lib.mkIf cfg.router.enable wiring.paths;

    # pyroclast contributes its model to a router it does not own, so a host that lists only
    # hm-pyroclast has a model nothing renders -- a config error, not a silently missing router.
    assertions = lib.mkIf cfg.router.enable [
      {
        assertion = router.active;
        message = ''
          features.pyroclast.router.enable needs "hm-llamaswap" in the host's feature list:
          pyroclast contributes its model to the router, and nothing renders it without hm-llamaswap.
        '';
      }
    ];
  };
}
