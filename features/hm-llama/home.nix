# 'hm-llama': llama.cpp's server on the card through Vulkan (./_package.nix), as a backend of the
# shared llama-swap router (features/hm-llamaswap), which loads a model on request and unloads it
# when idle so one 16 GB card can hold several GGUFs.
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile -> "hm-llama"), like
# every other feature. Registering with the router is a further opt-in: router.enable ships the
# writer, the units and the refresh.
#
# This module is the options; ./_server.nix ships the engine, the runner and the per-model unit,
# ./_router.nix contributes the models to the shared router, which owns the listener.
#
# A model is a userspace file, not a Nix entry: ~/.config/llama/models.json names every GGUF this
# host routes, and the writer renders it into the router's fragment dir, so adding a model is a file
# and no rebuild.
{
  lib,
  config,
  ...
}: {
  imports = [./_server.nix ./_router.nix];

  options.features.llama = {
    modelsFile = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/.config/llama/models.json";
      description = ''
        The userspace file naming this host's GGUFs. Each entry is llama.cpp's serve arguments
        (`args`) and an optional `ttl`; adding a model is a file here, not a Nix edit. Absent means
        this feature contributes no models.
      '';
    };

    serverPort = lib.mkOption {
      type = lib.types.port;
      default = 9933;
      description = ''
        Port llama-server listens on when an entry names no --port of its own. llama-swap fronts
        this port, so clients never talk to it; an entry's --port overrides it.
      '';
    };

    router = {
      enable = lib.mkEnableOption ''
        llama-swap in front of llama-server, which loads a model on request and unloads it when
        idle. Needs "hm-llamaswap" in the host's feature list: llama contributes models to that
        router, it does not own a listener.
      '';
    };

    # Internal: suites and smoke.sh drive the writer directly.
    fragmentWriter = lib.mkOption {
      type = lib.types.package;
      internal = true;
      description = "The writer that renders llama's fragment into the llama-swap store.";
    };
  };
}
