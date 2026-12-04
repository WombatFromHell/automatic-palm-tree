# 'hm-llama': llama.cpp's server on AMD through HIP (./_package.nix), as a backend of the shared
# llama-swap router (features/hm-llamaswap), which loads a model on request and unloads it when idle
# so one 16 GB card can hold several GGUFs.
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile -> "hm-llama"), like
# every other feature -- the feature list is the gate, no extra enable flag.
#
# A model is one entry in features.llama.models: the GGUF path plus the llama.cpp flags. Each entry
# is contributed to features.llamaswap.models as llama-swap's own `cmd` + `ttl`. This feature ships
# no unit, no port and no config file: the router owns the listener, the scalars and the file it
# reads. Neither llama.cpp nor llama-swap is patched -- `cmd` is a plain command line of llama.cpp's
# own flags, verbatim, so a flag this module has not heard of needs no option.
#
# The model list is eval data, so adding a model is a Nix edit and a rebuild; there is no run-time
# generator watching a directory here. That is the whole difference from hm-strata, whose run configs
# are userspace files PolyStrata writes.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.llama;

  # The unstable set carries the llama.cpp that reads these GGUFs (MTP drafting, unified KV); the
  # stable one is years behind. The ROCm stack comes from that same set (ROCm 7.2.4), so clang, hip
  # and rocblas are the ones this llama.cpp recipe is built against. hm-strata's engine still uses
  # the host set (7.2.3), so the two servers carry different ROCm store paths.
  server = pkgs.callPackage ./_package.nix {
    inherit (cfg) gpuTargets;
    llama-cpp = pkgs.unstable.llama-cpp;
    rocmPackages = pkgs.unstable.rocmPackages;
  };
in {
  options.features.llama = {
    # The GPU interface of the build in one option: the code objects llama.cpp compiles are this
    # list, so a card is named once.
    gpuTargets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["gfx1200" "gfx1201"];
      description = ''
        gfx architectures llama.cpp's HIP backend is compiled for. The RX 9070 names both RDNA4
        architectures; an empty list is refused, because HIP is the only backend this feature ships.
      '';
    };

    # One entry per GGUF. `args` are llama.cpp's own flags, verbatim, so a flag this module has not
    # heard of needs no option.
    models = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          gguf = lib.mkOption {
            type = lib.types.str;
            description = "Path to the GGUF. Required: llama-swap fetches nothing itself.";
          };
          args = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = "llama.cpp flags, appended after --model: --ctx-size, --ngl, --cache-type-k, the spec flags.";
          };
          ttl = lib.mkOption {
            type = lib.types.int;
            default = 300;
            description = "Seconds this model may sit idle before llama-swap unloads it. 0 disables unloading.";
          };
        };
      });
      default = {};
      description = ''
        The models this host routes, keyed by the name clients ask for. An empty list contributes
        nothing, so the router runs whatever the other backends handed it.
      '';
    };
  };

  # The server is on PATH for a shell run. The router's cmd names it by store path, so PATH is not
  # load-bearing, and llama-swap itself belongs to hm-llamaswap, not here.
  config.home.packages = [server];

  # llama-swap's cmd is the whole command line, and `${PORT}` is the port it assigns -- which is also
  # its default proxy target, so omitting it proxies to the wrong place. `\${PORT}` is escaped so Nix
  # does not interpolate it. No cmdStop: llama-swap forked this child and kills it on unload, so
  # systemd never has to free the card for a llama entry (unlike strata, whose engine is a unit).
  config.features.llamaswap.models =
    lib.mapAttrs (_name: m: {
      cmd = builtins.concatStringsSep " " (
        ["${lib.getExe server}" "--port" "\${PORT}" "--model" m.gguf] ++ m.args
      );
      inherit (m) ttl;
    })
    cfg.models;
}
