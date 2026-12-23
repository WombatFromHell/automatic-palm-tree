# The router half of hm-radiance: radiance *contributes* to the shared llama-swap router
# (features/hm-llamaswap) -- it does not own a listener. Options are declared in ./home.nix.
#
# A model is a config document, not a Nix entry: every <name>.yml under ~/.config/radiance
# (RADIANCE_CONFIG_DIR overriding) is routed, plus the names runConfigs ships, which only Nix can know
# at eval. The name is the llama-swap id, the radiance-server@ instance and the config file stem, so one
# string is the whole entry.
#
# The list is written at run time into the router's fragment dir as radiance.yaml, because the configs
# are userspace files eval cannot see. Each document carries its own `server.host`/`server.port`, so
# the proxy is read per model and two loaded models never share a listener; that means a YAML parser at
# run time (python3 + pyyaml), where hm-caldera uses jq because its configs are JSON -- radiance's
# config is YAML-only. Only `models` is contributed, since two sources setting the same top-level
# scalar is a merge error.
#
# llama-swap execs cmd as program+args and never through a shell, so cmd is routerKeep plus the name:
# it holds llama-swap's process open for the engine's whole lifetime (see lib/inference-router.nix).
# Both cmd and cmdStop are absolute store paths -- llama-swap inherits the unit's PATH, and a bare name
# there would depend on it. An idle model is unloaded by its own ttl; a hung engine is recovered by
# `systemctl --user restart radiance-server@<model>.service`, which llama-swap does not have to know
# about.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.radiance;
  router = config.features.llamaswap;

  routerKeep = inferenceRouter.mkKeeper {
    inherit pkgs;
    name = "radiance-router-keep";
    unit = "radiance-server@";
  };

  # Everything the writer needs from eval is baked into its text: the keeper, systemctl, the ttl, the
  # fragment dir and runConfigs as a JSON file. Only the userspace documents are read at run time.
  nixDocs = builtins.toFile "radiance-router-nix-docs.json" (builtins.toJSON cfg.runConfigs);
  # One package: the python runs from a quoted heredoc, so the shell expands nothing in it. The
  # heredoc body and its terminator sit at column 0 -- shellcheck rejects an indented one.
  fragmentWriter = pkgs.writeShellApplication {
    name = "radiance-router-config";
    # withPackages + /bin/python3, the house pattern: withPackages yields an env root, and running it
    # directly exits 126 (measured). A PATH entry for pyyaml alone leaves `import yaml` missing.
    text = ''      ${pkgs.python3.withPackages (ps: [ps.pyyaml])}/bin/python3 - <<'PY'
      import json, os, pathlib, sys
      import yaml

      # Python literals, not shell quoting: a store path is bare source here, and one with a leading
      # zero digit (`06n2v8...`) is a SyntaxError. toJSON always emits a quoted string.
      keep = ${builtins.toJSON (lib.getExe routerKeep)}
      systemctl = ${builtins.toJSON "${pkgs.systemd}/bin/systemctl"}
      ttl = ${toString cfg.router.ttl}
      fragment_dir = ${builtins.toJSON router.fragmentDir}
      nix_docs = json.loads(pathlib.Path(${builtins.toJSON nixDocs}).read_text())

      base = pathlib.Path(os.environ.get("XDG_CONFIG_HOME", str(pathlib.Path.home() / ".config")))
      cfg_dir = base / "radiance"
      out = base / fragment_dir / "radiance.yaml"

      # A document that does not parse, is empty, or is not a mapping keeps its name with an empty
      # one, so one broken config fails only its own model at load time -- never the whole fragment.
      def load(text, what):
          try:
              doc = yaml.safe_load(text) or {}
          except Exception as e:
              print("radiance-router-config: %s: %s" % (what, e), file=sys.stderr)
              return {}
          if not isinstance(doc, dict):
              print("radiance-router-config: %s: not a mapping" % what, file=sys.stderr)
              return {}
          return doc

      docs = {f.stem: load(f.read_text(), f.name) for f in sorted(cfg_dir.glob("*.y*ml"))}

      entries = {}
      for name in sorted(set(docs) | set(nix_docs)):
          doc = docs.get(name) or load(nix_docs.get(name, ""), name)
          server = doc.get("server") or {}
          model = (doc.get("models") or {}).get(name) or {}
          entry = {
              "cmd": "%s %s" % (keep, name),
              "cmdStop": "%s --user stop radiance-server@%s.service" % (systemctl, name),
              "proxy": "http://%s:%s" % (server.get("host", "127.0.0.1"), server.get("port", 8000)),
              "ttl": ttl,
          }
          # radiance's own context limit for the model, as llama-swap's static capability; a document
          # without one simply omits it. Other capability keys belong to the document's `capabilities:`.
          ctx = model.get("max-model-len")
          if isinstance(ctx, int) and not isinstance(ctx, bool) and ctx > 0:
              entry["capabilities"] = {"context": ctx}
          # The unit and the config file are named after the stem; the id llama-swap routes must be what
          # the document serves, or a request 404s on a model that loaded (measured).
          for served in list(doc.get("models") or {}) or [name]:
              if served in entries:
                  print("radiance-router-config: %s is claimed by two documents" % served, file=sys.stderr)
                  continue
              entries[served] = entry

      fragment = json.dumps({"models": entries}, sort_keys=True)
      # Rewrite only when something other than capabilities changed -- the name list, cmd, proxy or ttl.
      # A capabilities-only edit must not rewrite: any rewrite reloads the router, and a reload stops
      # the model that is serving. Capabilities self-heal on the next rewrite.
      def without_caps(text):
          models = json.loads(text).get("models", {})
          for entry in models.values():
              entry.pop("capabilities", None)
          return json.dumps(models, sort_keys=True)

      old = out.read_text() if out.exists() else "{}"
      if without_caps(fragment) == without_caps(old):
          sys.exit(0)
      # A dotfile in the same dir, so neither the merge nor the watcher picks up a half-written
      # fragment: both filter on the .yml/.yaml suffix.
      tmp = out.with_name(".radiance.%d.yaml" % os.getpid())
      tmp.write_text(fragment)
      tmp.replace(out)
      PY'';
  };

  wiring = inferenceRouter.mkRouterWiring {
    name = "radiance";
    refreshDescription = "Regenerate radiance's llama-swap fragment from its config documents";
    watchDescription = "Watch radiance's config dir for new models";
    watchDir = "%h/.config/radiance";
    execStart = lib.getExe fragmentWriter;
  };
in {
  config = {
    # The generator is on PATH so a refresh is a command, not a restart.
    home.packages = lib.optionals cfg.router.enable [routerKeep fragmentWriter];
    # Exported so suites and smoke.sh can run the writer without installing it.
    features.radiance.fragmentWriter = fragmentWriter;

    systemd.user.services = lib.mkIf cfg.router.enable wiring.services;
    systemd.user.paths = lib.mkIf cfg.router.enable wiring.paths;

    # radiance contributes models to a router it does not own, so a host that lists only hm-radiance
    # has models nothing renders -- a config error, not a silently missing router.
    assertions = lib.mkIf cfg.router.enable [
      {
        assertion = router.active;
        message = ''
          features.radiance.router.enable needs "hm-llamaswap" in the host's feature list:
          radiance contributes models to the router, and nothing renders them without it.
        '';
      }
    ];
  };
}
