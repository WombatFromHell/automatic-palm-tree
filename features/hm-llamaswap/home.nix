# 'hm-llamaswap': the llama-swap router itself. The router owns the unit, the port, and every
# scalar in llama-swap's config; backends (hm-strata, hm-llama) contribute
# `features.llamaswap.models` and write their own fragment into the shared runtime dir.
#
# The entries Nix knows at eval are rendered to one store file and passed as `-config`;
# `-config-dir` merges the fragments on top of it (verified against the pinned binary with
# `-validate`: fragments merge, and a duplicate model id is a hard error naming the file). A
# fragment cannot set a top-level scalar -- two sources with different values is a merge error --
# so `healthCheckTimeout` and `globalTTL` are set here and nowhere else.
#
# Listing this feature is the switch: it sets `features.llamaswap.active`, which every backend
# asserts against, and the schema's own assertion refuses a host that contributes models without it.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.llamaswap;

  # A null serialises as `cmdStop: null` / `proxy: null`, which would override llama-swap's own
  # default rather than leaving it unset, so an entry carries only what it actually says.
  entry = m: lib.filterAttrs (_: v: v != null) m;

  # JSON is a YAML subset and llama-swap's yaml.v3 parser reads it; the chilled nixpkgs pin has no
  # lib.formats, so this is built with builtins.toJSON rather than a YAML writer.
  #
  # The text is bound separately and exported as features.llamaswap.evalConfigText, so the suites can
  # assert on what the router is handed without reading the store file -- reading it builds every
  # store path the text names (the llama.cpp server).
  configText = builtins.toJSON {
    models = lib.mapAttrs (_: entry) cfg.models;
    inherit (cfg) healthCheckTimeout;
    globalTTL = cfg.ttl;
  };
  evalConfig = pkgs.writeText "llama-swap-config.json" configText;
in {
  # Listing this feature is the switch: `active` is set unconditionally, and everything the router
  # ships is gated on it so a host that sets it back to false ships nothing.
  config = {
    features.llamaswap.active = true;
    features.llamaswap.evalConfigText = configText;

    # shortcut: pkgs.llama-swap reads go.mod/go.sum from a fetched source (import from derivation),
    # so iets defers the whole eval to standard nix on router hosts; upgrade by vendoring it with
    # an explicit goModules path.
    home.packages = lib.optionals cfg.active [pkgs.llama-swap];

    systemd.user.services.llama-swap = lib.mkIf cfg.active {
      Unit.Description = "llama-swap model router";
      Install.WantedBy = ["default.target"];
      Service = {
        # %t is tmpfs, so the fragment dir is empty after a reboot; the merge needs it to exist.
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p %t/${cfg.fragmentDir}";
        ExecStart = "${lib.getExe pkgs.llama-swap} -config=${evalConfig} -config-dir=%t/${cfg.fragmentDir} -listen=${cfg.bindAddress}:${toString cfg.port} -watch-config";
        Restart = "always";
        RestartSec = "5";
        # A stop takes the loaded child with it (control-group is systemd's default KillMode):
        # llama-swap does not run a model's cmdStop on SIGTERM, so nothing else frees the GPU.
        TimeoutStopSec = 10;
      };
    };
  };
}
