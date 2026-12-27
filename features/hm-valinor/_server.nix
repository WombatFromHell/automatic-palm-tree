# The inference-server half of hm-valinor: the engine closure (./_package.nix), the wrapper that
# starts the routed model, and the unit llama-swap stops. Options are declared in ./home.nix.
#
# The wrapper is the whole contract, and lives in lib/inference-router.nix#mkDocServer: argv
# `llama-server --model <doc's model> --port <doc's port, else serverPort>`, the document's own
# .serveArgs verbatim (engine:-prefixed tokens resolving against the engine's directory), then
# extraServeArgs verbatim; the document's .env object is exported into the engine's environment.
# The document is a userspace YAML or JSON file (~/.config/valinor/<instance>.<ext>,
# VALINOR_CONFIG_DIR overriding) -- the radiance pattern -- because valinor defines no config format of its own.
# The module owns the lifecycle; upstream owns flag semantics, so the tail is an untyped list
# and this file never has to track a CLI that can change.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ...
}: let
  cfg = config.features.valinor;

  engine = pkgs.callPackage ./_package.nix {};

  # The runtime HIP library: the engine dlopens libamdhip64 from the TheRock core prefix, and
  # libhipblas/librocblas live in the runtime lib. Same TheRock resolution the package uses.
  therockLib =
    (import ../../lib/therock.nix {inherit lib;})
    {
      inherit pkgs;
      inherit (cfg) gpuTargets;
      inherit (pkgs) tackPins;
    };

  # The engine path rides in Environment, not in the wrapper's text: the suites read the wrapper's
  # text without realizing a HIP build (the radiance pattern, RADIANCE_RUN).
  valinorServer = inferenceRouter.mkDocServer {
    inherit pkgs;
    name = "valinor-server";
    configDirEnv = "VALINOR_CONFIG_DIR";
    configDir = "$HOME/.config/valinor";
    portDefault = cfg.serverPort;
    engineEnvVar = "VALINOR_BIN";
    extraArgs = cfg.extraServeArgs;
    setup = ''
      : "''${VALINOR_BIN:?valinor needs VALINOR_BIN: the engine to exec}"
      : "''${VALINOR_RPATH:?valinor needs VALINOR_RPATH: the LD_LIBRARY_PATH for HIP/ROCm}"
    '';
    preExec = ''
      export LD_LIBRARY_PATH="''${VALINOR_RPATH}:''${LD_LIBRARY_PATH:-}"
    '';
  };
in {
  config.home.packages = [engine] ++ lib.optionals cfg.router.enable [valinorServer];

  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "valinor-server";
    description = "Valinor inference server";
    exe = lib.getExe valinorServer;
    router = config.features.llamaswap;
    memlock = false;
    env = [
      "VALINOR_BIN=${engine}/llama-server"
      "VALINOR_RPATH=${therockLib.rock.runtime}/lib:${therockLib.rock.runtime}/lib/llvm/lib:${therockLib.rock.core}/_rocm_sdk_core/lib"
    ];
  });
}
