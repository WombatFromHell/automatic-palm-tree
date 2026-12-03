# The router half of hm-strata: llama-swap fronts the inference API and decides when a model is
# loaded, so nothing here starts a server. Options are declared in ./home.nix.
#
# The model name is the llama-swap id, the strata-server@ instance and the run config file name, so
# one string per model is the whole entry. llama-swap execs cmd as program+args and never through a
# shell (it splits the string and fork/execs the first token), so the start-and-stay-alive steps are
# routerKeep below: cmd is that program plus the name, and it holds llama-swap's process open for the
# engine's whole lifetime. cmdStop is what frees the GPU; killing
# only the client would end the systemctl client, not the engine. An idle model is unloaded by ttl;
# a hung engine is recovered by `systemctl --user restart strata-server@<model>.service`, which
# llama-swap does not have to know about.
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
  # llama-swap nests every entry under a top-level `models` key (config-schema.json requires it);
  # the name is the id clients use, so it is also the unit instance and the run config file name.
  routerConfig = {
    models = lib.listToAttrs (map (name:
      lib.nameValuePair name {
        # A PATH name, not a store path: the YAML is built with toFile, which may not reference a
        # derivation. llama-swap resolves cmd's first token with LookPath, and home.packages below
        # links this script into ~/.local/bin, which the user manager's PATH lists first.
        cmd = "strata-router-keep ${name}";
        cmdStop = "systemctl --user stop strata-server@${name}.service";
        proxy = "http://${cfg.bindAddress}:${toString cfg.serverPort}";
        ttl = cfg.router.ttl;
      })
    cfg.router.models);
  };

  # toFile, not writeText: the config is realized at eval, so a router that never runs builds
  # nothing and a suite can read it straight back. nixpkgs' toYAML is toJSON, and llama-swap's
  # yaml.v3 parser accepts JSON because JSON is a YAML subset.
  routerYaml = builtins.toFile "strata-router.yaml" (lib.generators.toYAML {} routerConfig);
in {
  # shortcut: pkgs.llama-swap reads go.mod/go.sum from a fetched source (import from derivation), so
  # iets defers the whole eval to standard nix on router hosts; upgrade by vendoring it with an
  # explicit goModules path.
  # llama-swap and the keep script: cmd names the script by PATH, so it has to be on PATH.
  config.home.packages = lib.optionals cfg.router.enable [pkgs.llama-swap routerKeep];

  config.systemd.user.services = lib.mkIf cfg.router.enable {
    strata-router = {
      Unit.Description = "llama-swap router in front of PolyStrata";
      Install.WantedBy = ["default.target"];
      Service = {
        ExecStart = "${lib.getExe pkgs.llama-swap} --config=${routerYaml} --listen=${cfg.bindAddress}:${toString cfg.router.port}";
        Restart = "always";
        RestartSec = "5";
        TimeoutStopSec = 10;
      };
    };
  };
}
