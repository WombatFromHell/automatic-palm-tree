# The router half of hm-strata: llama-swap fronts the inference API and decides when a model is
# loaded, so nothing here starts a server. Options are declared in ./home.nix.
#
# The model name is the llama-swap id, the strata-server@ instance and the run config file name, so
# one string per model is the whole entry. cmd keeps llama-swap's process alive for the engine's
# whole lifetime (systemctl wait) and cmdStop is what frees the VRAM: killing llama-swap's child
# would only end the systemctl client. An idle model is unloaded by ttl; a hung engine is recovered
# by `systemctl --user restart strata-server@<model>.service`, which llama-swap does not have to
# know about.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.strata;

  # llama-swap nests every entry under a top-level `models` key (config-schema.json requires it);
  # the name is the id clients use, so it is also the unit instance and the run config file name.
  routerConfig = {
    models = lib.listToAttrs (map (name: lib.nameValuePair name {
      cmd = "systemctl --user start strata-server@${name}.service && systemctl --user wait strata-server@${name}.service";
      cmdStop = "systemctl --user stop strata-server@${name}.service";
      proxy = "http://${cfg.bindAddress}:${toString cfg.serverPort}";
      ttl = cfg.router.ttl;
    }) cfg.router.models);
  };

  # toFile, not writeText: the config is realized at eval, so a router that never runs builds
  # nothing and a suite can read it straight back. nixpkgs' toYAML is toJSON, and llama-swap's
  # yaml.v3 parser accepts JSON because JSON is a YAML subset.
  routerYaml = builtins.toFile "strata-router.yaml" (lib.generators.toYAML {} routerConfig);
in {
  # shortcut: pkgs.llama-swap reads go.mod/go.sum from a fetched source (import from derivation), so
  # iets defers the whole eval to standard nix on router hosts; upgrade by vendoring it with an
  # explicit goModules path.
  config.home.packages = lib.optionals cfg.router.enable [pkgs.llama-swap];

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
