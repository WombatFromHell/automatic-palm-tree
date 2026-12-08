# 'hm-llamaswap': the llama-swap router itself. The router owns the unit, the port, and every
# scalar in llama-swap's config; backends (hm-strata, hm-llama) write their own fragment into the
# shared config dir, ~/.config/llama-swap, where a user's own *.yml merges alongside them -- the
# store convention. So backend models are userspace files, not eval data.
#
# ExecStart is a shim, not the binary: llama-swap crash-loops on a bad fragment (`Restart=always`
# hides it), so the shim validates the merge natively (`-validate`), then checks every fragment's
# `cmd:` executable exists, and only then execs llama-swap with its arguments unchanged. A stale
# user yml fails loudly at start, naming the file, instead of loop-booting.
# shortcut: realizability parses only single-line `cmd:` values; upgrade if `cmd: >-` blocks ever
# appear in fragments, where a miss means an unchecked cmd rather than a wrong verdict.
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

  # The unit's ExecStart binary. Validate first (a duplicate id names its file), then every
  # fragment's cmd executable, then exec with the arguments untouched.
  routerShim = pkgs.writeShellApplication {
    name = "llama-swap-router";
    runtimeInputs = [pkgs.coreutils pkgs.gawk];
    text = ''
      swap="${lib.getExe pkgs.unstable.llama-swap}"
      "$swap" "$@" -validate

      dir=""
      prev=""
      for a in "$@"; do
        case "$a" in
          -config-dir=*) dir="''${a#-config-dir=}" ;;
          -config-dir) prev=1 ;;
          *) if [ "$prev" = 1 ]; then dir="$a"; prev=0; fi ;;
        esac
      done
      if [ -n "$dir" ]; then
        for f in "$dir"/*.yml "$dir"/*.yaml; do
          [ -e "$f" ] || continue
          awk '/^[[:space:]]*cmd:/ { if ($2 != ">-") print $2 }' "$f" | while read -r cmd; do
            if [ ! -x "$cmd" ]; then
              echo "llama-swap-router: ''${f##*/} cmd not executable: $cmd" >&2
              exit 1
            fi
          done
        done
      fi
      exec "$swap" "$@"
    '';
  };
in {
  # Listing this feature is the switch: `active` is set unconditionally, and everything the router
  # ships is gated on it so a host that sets it back to false ships nothing.
  config = {
    features.llamaswap = {
      active = true;
      evalConfigText = configText;
      # Exported so suites can drive the shim directly; the unit's ExecStart names it.
      inherit routerShim;
    };

    # unstable, not the chilled pin: the router needs -config-dir, which llama-swap added in v230
    # and the chilled pin ships 224 -- it rejects the flag and crash-loops before it ever listens.
    # shortcut: the Go build reads go.mod/go.sum from a fetched source (import from derivation),
    # so iets defers the whole eval to standard nix on router hosts; upgrade by vendoring it with
    # an explicit goModules path.
    # globalTTL defaults to 0, so nothing reclaims VRAM on its own: llama-swap-unload frees every
    # loaded model gracefully (cmdStop + unloadTimeout) with the router staying up.
    home.packages = lib.optionals cfg.active [
      pkgs.unstable.llama-swap
      (pkgs.writeShellScriptBin "llama-swap-unload" ''
        exec ${lib.getExe pkgs.curl} -sfX POST http://${cfg.bindAddress}:${toString cfg.port}/api/models/unload
      '')
    ];
    systemd.user.services.llama-swap = lib.mkIf cfg.active {
      Unit.Description = "llama-swap model router";
      Install.WantedBy = ["default.target"];
      Service = {
        # %h persists across reboot, but a fresh host has no ~/.config/<dir> yet; the merge needs it.
        ExecStartPre = "${pkgs.coreutils}/bin/mkdir -p %h/.config/${cfg.fragmentDir}";
        ExecStart = "${lib.getExe routerShim} -config=${evalConfig} -config-dir=%h/.config/${cfg.fragmentDir} -listen=${cfg.bindAddress}:${toString cfg.port} -watch-config";
        Restart = "always";
        RestartSec = "5";
        # A stop takes the loaded child with it (control-group is systemd's default KillMode):
        # llama-swap does not run a model's cmdStop on SIGTERM, so nothing else frees the GPU.
        TimeoutStopSec = 10;
      };
    };
  };
}
