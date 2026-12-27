# The router half of hm-pyroclast: pyroclast *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# The fragment is rendered at run time from the config dir: every ~/.config/pyroclast/<name>.yaml
# (.json is a backup) is one routed model, named after the llama-swap id, the unit instance and the
# file stem, so the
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


  python = pkgs.python3.withPackages (ps: [ps.pyyaml]);
  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "pyroclast-router-keep";
    unit = "pyroclast-server@";
  };
  # One document, one entry; a bad document is logged and skipped, never fatal -- the router keeps
  # serving the models it has. Discovery and parsing are shared with the router CLI
  # (lib/inference-router.py): .yaml is first-class, .json a backup, and a stem present as both is
  # rejected instead of guessed. Rewrite only when the rendered fragment differs from what is on
  # disk, so a refresh that changes nothing never reloads the router -- and a reload stops the
  # model that is serving. The dotfile dance keeps a half-written fragment out of the merge and
  # the watcher. JSON is a YAML subset and llama-swap's parser reads it.
  fragmentWriter = pkgs.writeShellApplication {
    name = "pyroclast-router-config";
    text = ''
      base="''${XDG_CONFIG_HOME:-$HOME/.config}"
      exec ${python}/bin/python3 - "$base/${router.fragmentDir}" <<'PY'
      import importlib.util, json, os, pathlib, sys

      spec = importlib.util.spec_from_file_location(
          "inference_router", "${../../lib/inference-router.py}")
      ir = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(ir)

      fragment_dir = pathlib.Path(sys.argv[1])
      cfg_dir = fragment_dir.parent / "pyroclast"
      out = fragment_dir / "pyroclast.yaml"

      keep = "${lib.getExe routerKeep}"
      systemctl = "${pkgs.systemd}/bin/systemctl"
      ttl = ${toString cfg.router.ttl}
      default_port = ${toString cfg.serverPort}
      extra_args = ${builtins.toJSON cfg.extraServeArgs}

      def report(error):
          print("pyroclast-router-config: %s" % error, file=sys.stderr)

      # A missing config dir means no models yet, not an error.
      try:
          documents = ir.discover_documents(cfg_dir) if cfg_dir.is_dir() else {}
      except ir.DocumentError as error:
          report(error)
          sys.exit(1)

      entries = {}
      for stem, path in documents.items():
          try:
              doc = ir.load_routing_document(path, default_port, extra_args)
          except ir.DocumentError as error:
              report(error)
              continue
          entries[stem] = {
              "cmd": "%s %s" % (keep, stem),
              "cmdStop": "%s --user stop pyroclast-server@%s.service" % (systemctl, stem),
              "proxy": "http://127.0.0.1:%s" % doc["port"],
              "ttl": ttl,
          }
          if "capabilities" in doc:
              entries[stem]["capabilities"] = doc["capabilities"]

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
in {
  config = inferenceRouter.mkRouterConfig {
    name = "pyroclast";
    enable = cfg.router.enable;
    inherit router routerKeep fragmentWriter;
    refreshDescription = "Render pyroclast's llama-swap fragment";
    watchDescription = "Watch pyroclast's config dir for new models";
    watchDir = "%h/.config/pyroclast";
    assertionMessage = ''
      features.pyroclast.router.enable needs "hm-llamaswap" in the host's feature list:
      pyroclast contributes its model to the router, and nothing renders it without hm-llamaswap.
    '';
  };
}
