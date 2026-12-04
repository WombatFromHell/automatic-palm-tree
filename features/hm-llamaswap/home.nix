# 'hm-llamaswap': the llama-swap router itself. The router owns the unit, the port, and every
# scalar in llama-swap's config; backends (hm-strata, hm-llama) write their own fragment into the
# shared runtime dir, so their models are userspace files, not eval data.
#
# The scalars the router owns are rendered to one store file and passed as `-config`; `-config-dir`
# merges the backends' fragments on top of it (verified against the pinned binary with `-validate`:
# fragments merge, and a duplicate model id is a hard error naming the file). A fragment cannot set a
# top-level scalar -- two sources with different values is a merge error -- so `healthCheckTimeout`
# and `globalTTL` are set here and nowhere else.
#
# Listing this feature is the switch: it sets `features.llamaswap.active`, which every backend
# asserts against, so a host that lists a backend without the router is a config error.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.llamaswap;

  # JSON is a YAML subset and llama-swap's yaml.v3 parser reads it; the chilled nixpkgs pin has no
  # lib.formats, so this is built with builtins.toJSON rather than a YAML writer.
  #
  # The text is bound separately and exported as features.llamaswap.evalConfigText, so the suites
  # assert on the scalars the router hands llama-swap without reading the store file.
  configText = builtins.toJSON {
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

    # unstable, not the chilled pin: the router needs -config-dir, which llama-swap added in v230
    # and the chilled pin ships 224 -- it rejects the flag and crash-loops before it ever listens.
    # shortcut: the Go build reads go.mod/go.sum from a fetched source (import from derivation),
    # so iets defers the whole eval to standard nix on router hosts; upgrade by vendoring it with
    # an explicit goModules path.
    home.packages = lib.optionals cfg.active [pkgs.unstable.llama-swap];
    systemd.user.services.llama-swap = lib.mkIf cfg.active {
      Unit.Description = "llama-swap model router";
      Install.WantedBy = ["default.target"];
      Service = {
        # %t is tmpfs, so the fragment dir is empty after a reboot; the merge needs it to exist.
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p %t/${cfg.fragmentDir}";
        ExecStart = "${lib.getExe pkgs.unstable.llama-swap} -config=${evalConfig} -config-dir=%t/${cfg.fragmentDir} -listen=${cfg.bindAddress}:${toString cfg.port} -watch-config";
        Restart = "always";
        RestartSec = "5";
        # A stop takes the loaded child with it (control-group is systemd's default KillMode):
        # llama-swap does not run a model's cmdStop on SIGTERM, so nothing else frees the GPU.
        TimeoutStopSec = 10;
      };
    };
  };
}
