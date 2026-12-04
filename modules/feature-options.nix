# Feature-option namespace: every feature module may read these options, and the
# two builders apply this module to both the NixOS and the Home Manager namespace.
#
# `features.llamaswap` is the router's schema. The router owns the unit, the port and every scalar
# in llama-swap's config; a backend (hm-strata, hm-llama) contributes `models` entries and writes
# its own fragment into the shared dir. Scalars cannot be contributed: llama-swap's merge refuses
# two sources setting a different value for the same top-level key, verified against the pinned
# binary with `-validate`.
{
  lib,
  config,
  options,
  ...
}: {
  options = {
    extraGroups = lib.mkOption {
      # attrset (feature -> [groups]) so multiple features merge by key, not last-wins
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = {};
      internal = true;
      description = "Groups to add isAdmin-enabled users to when this feature is enabled.";
    };
    # Nested under `features`, the namespace every feature module declares into.
    features.llamaswap = {
      active = lib.mkOption {
        type = lib.types.bool;
        default = false;
        internal = true;
        description = ''
          Set by hm-llamaswap: the router unit exists, so a backend that contributes models has
          something that renders them. A host that lists no router module gets no router.
        '';
      };

      bindAddress = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1";
        description = "Address llama-swap listens on.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 9931;
        description = "Port llama-swap listens on; this is the port clients use.";
      };

      fragmentDir = lib.mkOption {
        type = lib.types.str;
        default = "llamaswap";
        description = ''
          Directory under XDG_RUNTIME_DIR holding every backend's fragment. llama-swap merges the
          *.yml/*.yaml files in it with the config eval renders; a backend writes one file there.
        '';
      };

      healthCheckTimeout = lib.mkOption {
        type = lib.types.int;
        default = 300;
        description = ''
          Seconds llama-swap waits for a loaded model's endpoint to answer. One number for the whole
          router, because a fragment setting a different value is a merge error: size it by the
          slowest load any backend does on this host.
        '';
      };

      ttl = lib.mkOption {
        type = lib.types.int;
        default = 0;
        description = ''
          globalTTL: seconds a model may sit idle before being unloaded, for entries that say -1.
          0 disables unloading. An entry's own ttl wins.
        '';
      };

      # The router's config as eval rendered it, before it is written to the store. Internal: the
      # suites assert on it directly, because reading the store file builds every store path its text
      # names (the llama.cpp server).
      evalConfigText = lib.mkOption {
        type = lib.types.str;
        default = "";
        internal = true;
        description = "llama-swap's main config, rendered from every contribution.";
      };
    };
  };

  config.warnings = lib.optionals (config.extraGroups != {} && !(lib.hasAttrByPath ["users" "users"] options)) [
    "Feature module declares extraGroups ${builtins.toJSON config.extraGroups} but 'users.users' is unavailable in standalone home-manager modules."
  ];
}
