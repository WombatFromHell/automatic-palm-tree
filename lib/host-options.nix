{
  lib,
  optLib,
  ...
}:
# ── host option schema ──
# Every host file is validated against this. `features` is the single source
# of truth for what a host enables; the loader derives everything else.
#
# The schema is split by ownership, so the groups replace the subtract-list that
# used to have to stay in step with it:
#   hostFacts        - what a host file declares about the machine
#   authoringOptions - what a host file wires in (modules and features)
#   derivedOptions   - owned by discovery / the builders, a host file cannot set
# hostOptions is what a host file is validated against; flakeHostOptions is what
# config.flakeHost is typed with.
let
  hostFacts = {
    system = optLib.strOpt ''
      System architecture (e.g., x86_64-linux).

      Every host here is x86_64-linux (DESIGN.md, Input boundary); a host targeting
      another system overrides this. One default instead of restating it per file.
    '' "x86_64-linux";
    isNixOS = optLib.boolOpt "Whether to build a NixOS configuration for this host." false;
    # Named for what it gates (ADR-a742baa1): true means a layout may partition the
    # whole drive; false means a layout may declare only partitions NixOS owns.
    ownsWholeDisk = optLib.boolOpt "Whether this host's drive is NixOS's alone, so a gpt layout may partition it." false;
    # Typed from the driver table's own names (lib/gpu-vendors.nix takes the packages a row names
    # as arguments, so attrNames of it forces nothing), so a vendor lib/graphics.nix cannot pin is
    # not a legal value here -- and adding a row makes it legal without touching this file.
    gpuVendor = lib.mkOption {
      type = lib.types.enum (lib.attrNames (import ./gpu-vendors.nix {}));
      description = ''
        The host's GPU vendor. lib/graphics.nix keys its discovery pins by this: each row names the
        Vulkan manifest, VA driver and EGL vendor the hardware needs. Declared as a fact and typed
        from the table, so a host cannot reach a wrapper with a vendor the table does not know.
      '';
      default = "amd";
    };
    users = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          enabled =
            optLib.boolOpt ''
              Whether this user exists on the host.

              False drops them from every derived username list, so isAdmin and hmEnabled
              stop mattering for them.
            ''
            true;
          isAdmin =
            optLib.boolOpt ''
              Whether the user joins the wheel group.

              Means nothing when isNixOS is false: host-lib forces it false there, and
              host-facts warns.
            ''
            false;
          hmEnabled =
            optLib.boolOpt ''
              Whether the user gets a Home Manager configuration.

              Not sufficient alone: the username also needs an entry in homeModules.
            ''
            true;
        };
      });
      default = {};
      description = "Users defined for this host.";
    };
  };

  authoringOptions = {
    features = optLib.strListOpt "Features to enable for this host." [];
    nixosModules = lib.mkOption {
      type = lib.types.listOf lib.types.unspecified;
      default = [];
      description = "Host-local NixOS modules.";
    };
    homeModules = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.unspecified);
      default = {};
      description = "Per-user Home Manager modules, keyed by username.";
    };
  };

  derivedOptions = {
    # No default: a builder that forgets one of these fails loudly instead of
    # silently yielding an empty list.
    name = lib.mkOption {
      type = lib.types.str;
      description = "Host name, taken by discovery from hosts/<name>.nix or hosts/<name>/.";
    };
    osUsernames = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Usernames NixOS creates for this host.";
    };
    adminUsernames = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Enabled usernames declared as isAdmin.";
    };
    hmUsernames = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Host users that get a Home Manager configuration.";
    };
  };

  hostOptions = {
    options = hostFacts // authoringOptions;
  };

  flakeHostOptions = hostFacts // derivedOptions;
in {
  inherit hostOptions flakeHostOptions;
}
