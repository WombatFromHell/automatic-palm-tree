# The inference-server half of hm-pyroclast: the engine closure (./_package.nix), the wrapper that
# starts the routed model, and the unit llama-swap stops. Options are declared in ./home.nix.
#
# The wrapper is the whole contract: argv `pyroclast serve --model <doc's model> --port <doc's
# port, else serverPort>`, the document's own .serveArgs verbatim, then extraServeArgs verbatim.
# The document is a userspace file
# (~/.config/pyroclast/<instance>.json, PYROCLAST_CONFIG_DIR overriding) -- the radiance pattern --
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
  pyroclastServer = pkgs.writeShellApplication {
    name = "pyroclast-server";
    runtimeInputs = [pkgs.jq python3Pillow];
    text = ''
      inst=''${1:?usage: pyroclast-server <model>}
      config_dir="''${PYROCLAST_CONFIG_DIR:-$HOME/.config/pyroclast}"
      : "''${PYROCLAST_BIN:?pyroclast needs PYROCLAST_BIN: the engine to exec}"
      : "''${PYROCLAST_HIP:?pyroclast needs PYROCLAST_HIP: the libamdhip64.so to dlopen}"

      config="$config_dir/$inst.json"
      [ -f "$config" ] || {
        echo "pyroclast-server: no config for $inst, in $config_dir" >&2
        exit 1
      }
      model=$(jq -er '.model' "$config") || {
        echo "pyroclast-server: $config has no .model" >&2
        exit 1
      }
      # The port rule is the writer's, verbatim: a positive int overrides the default, anything
      # else is the default, so the fragment's proxy and the listener cannot drift.
      port=$(jq -r 'if (.port | type) == "number" and .port > 0 then .port else ${toString cfg.serverPort} end' "$config")

      # Per-document engine flags -- the serveArgs key home.nix anticipates: a model whose side
      # table lives in its own file (Qwen4's --ple) carries them in its document, not the global
      # tail. Guarded to an array so a typo fails loudly instead of being dropped.
      jq -e '((.serveArgs // []) | type) == "array"' "$config" >/dev/null || {
        echo "pyroclast-server: $config .serveArgs must be an array of strings" >&2
        exit 1
      }
      mapfile -t serve_args < <(jq -r '.serveArgs[]? // empty' "$config")

      exec "$PYROCLAST_BIN" serve --model "$model" --port "$port" ''${serve_args[@]+"''${serve_args[@]}"} ${lib.escapeShellArgs cfg.extraServeArgs}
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
