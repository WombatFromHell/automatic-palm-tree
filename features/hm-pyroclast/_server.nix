# The inference-server half of hm-pyroclast: the engine closure (./_package.nix), the wrapper that
# starts the routed model, and the unit llama-swap stops. Options are declared in ./home.nix.
#
# The wrapper is the whole contract, and lives in lib/inference-router.nix#mkDocServer: argv
# `pyroclast serve --model <doc's model> --port <doc's port, else serverPort>`, the document's own
# .serveArgs verbatim (engine:-prefixed tokens resolving against the engine's directory), then
# extraServeArgs verbatim; the document's .env object is exported into the engine's environment.
# The document is a userspace YAML or JSON file
# (~/.config/pyroclast/<instance>.<ext>, PYROCLAST_CONFIG_DIR overriding) -- the radiance pattern --
# because pyroclast defines no config format of its own. The module owns the lifecycle; upstream
# owns flag semantics, so the tail is an untyped list and this file never has to track a CLI that
# can change.
{
  lib,
  config,
  pkgs,
  inferenceRouter,
  ccacheLib,
  ...
}: let
  cfg = config.features.pyroclast;
  inherit (cfg) gpuTargets;

  engine = pkgs.callPackage ./_package.nix {inherit gpuTargets ccacheLib;};

  # The runtime HIP library: pyroclast dlopens the exact file from PYROCLAST_HIP (src/hip.rs),
  # and libamdhip64 lives in the SDK's core prefix. Same TheRock resolution the package uses.
  therockLib =
    (import ../../lib/therock.nix {inherit lib;})
    {
      inherit pkgs gpuTargets;
      inherit (pkgs) tackPins;
    };

  # picture.rs shells out to `python3` with a Pillow decoder for image inputs, so the wrapper's
  # PATH carries an interpreter that can import PIL -- withPackages, the house pattern.
  python3Pillow = pkgs.python3.withPackages (ps: [ps.pillow]);

  # The engine path rides in Environment, not in the wrapper's text: the suites read the wrapper's
  # text without realizing a HIP build (the radiance pattern, RADIANCE_RUN).
  pyroclastServer = inferenceRouter.mkDocServer {
    inherit pkgs;
    name = "pyroclast-server";
    configDirEnv = "PYROCLAST_CONFIG_DIR";
    configDir = "$HOME/.config/pyroclast";
    portDefault = cfg.serverPort;
    engineEnvVar = "PYROCLAST_BIN";
    commandArgs = ["serve"];
    extraArgs = cfg.extraServeArgs;
    runtimeInputs = [python3Pillow];
    setup = ''
      : "''${PYROCLAST_BIN:?pyroclast needs PYROCLAST_BIN: the engine to exec}"
      : "''${PYROCLAST_HIP:?pyroclast needs PYROCLAST_HIP: the libamdhip64.so to dlopen}"
    '';
  };
in {
  config.home.packages = [engine] ++ lib.optionals cfg.router.enable [pyroclastServer];

  # memlock false: pyroclast never mlocks (verified: no mlock anywhere in src); it mmaps and asks
  # for huge pages instead, which needs no limit.
  config.systemd.user.services = lib.mkIf cfg.router.enable (inferenceRouter.mkServerUnit {
    unit = "pyroclast-server";
    description = "Pyroclast inference server";
    exe = lib.getExe pyroclastServer;
    router = config.features.llamaswap;
    memlock = false;
    env =
      [
        "PYROCLAST_BIN=${engine}/bin/pyroclast"
        "PYROCLAST_HIP=${therockLib.rock.core}/_rocm_sdk_core/lib/libamdhip64.so"
      ]
      ++ lib.optionals cfg.hugepages ["PYROCLAST_HUGEPAGES=1"];
  });
}
