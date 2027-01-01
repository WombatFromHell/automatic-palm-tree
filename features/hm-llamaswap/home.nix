# 'hm-llamaswap': the llama-swap router itself. The router owns the unit, the port, and every
# scalar in llama-swap's config; backends (hm-strata, hm-llama) write their own fragment into the
# shared config dir, ~/.config/llama-swap, where a user's own *.yml merges alongside them -- the
# store convention. So backend models are userspace files, not eval data.
#
# ExecStart is a shim, not the binary: llama-swap crash-loops on a bad merge (`Restart=always`
# hides it), so the shim validates the merge natively (`-validate`) and only then execs llama-swap
# with its arguments unchanged. Whether a listed model can be served is not the shim's call: a
# stale fragment names a keeper whose unit is gone, and that keeper refuses its own model by name
# while the rest of the router keeps serving.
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

  # Which fragments survive: the feature list decides what is imported and router.enable decides
  # what is routed, so one inferred set covers a backend that is gone and one whose router is off.
  routedFragments = lib.concatStringsSep " " (
    lib.attrNames (lib.filterAttrs (_: f: f.router.enable or false) config.features)
  );
  # The unit's ExecStart binary: validate the merge (a duplicate id names its file), then exec with
  # the arguments untouched.
  routerShim = pkgs.writeShellApplication {
    name = "llama-swap-router";
    text = ''
      swap="${lib.getExe pkgs.unstable.llama-swap}"
      "$swap" "$@" -validate
      exec "$swap" "$@"
    '';
  };

  # Shared by handoff and unload: stop every active *-server@*.service instance (the backstop for
  # manually-started ones -- mkServerUnit's BindsTo already cascades a router stop to the routed
  # ones), stop llama-swap, install a restore trap, and sleep 5. A frozen consumer must not wedge
  # the window: each stop is bounded, a survivor is SIGKILLed cgroup-wide, and a unit that still
  # will not stop (a process wedged on the GPU driver, say) is left behind with the run marked
  # failed rather than aborting the flow -- everything else still unloads and the router still
  # comes back. Restore unmasks every enumerated unit before restarting the router: an external
  # harness may have masked a server unit to keep llama-swap from reviving it during the
  # handoff, and a masked unit would not come back on the BindsTo-propagated restart. A nonzero
  # command status is preserved, while a restore failure turns a successful command into a failure.
  inferenceFlow = ''
    stop_failed=0
    stop_unit() {
      if timeout 25 systemctl --user stop "$1"; then
        return 0
      fi
      systemctl --user kill --signal=SIGKILL --kill-who=all "$1" || true
      timeout 10 systemctl --user stop "$1" || stop_failed=1
      return 0
    }
    units=$(systemctl --user list-units --type=service --no-legend | awk '$1 ~ /-server@[^ ]*\.service$/ && $3 == "active" { print $1 }') || exit 1
    for unit in $units; do
      stop_unit "$unit"
    done
    stop_unit llama-swap.service
    restore() {
      status=$?
      trap - EXIT
      restore_failed=0
      for unit in $units; do
        systemctl --user unmask "$unit" || restore_failed=1
      done
      systemctl --user restart llama-swap.service || restore_failed=1
      if [ "$status" -eq 0 ] && [ "$stop_failed" -ne 0 ]; then
        status=1
      fi
      if [ "$status" -eq 0 ]; then
        status=$restore_failed
      fi
      exit "$status"
    }
    trap restore EXIT
    sleep 5
  '';

  handoff = pkgs.writeShellApplication {
    name = "llama-handoff";
    runtimeInputs = [pkgs.systemd pkgs.coreutils pkgs.gawk];
    text = ''
      [ "$#" -ge 1 ] || { echo "usage: llama-handoff <cmd> [args...]" >&2; exit 2; }
      ${inferenceFlow}
      [ "$stop_failed" -eq 0 ] || { echo "llama-handoff: a unit did not stop; not running the command against possibly-held VRAM" >&2; exit 1; }
      "$@"
    '';
  };

  # Unload has the same aggressive stop/restore window without running a command.
  unload = pkgs.writeShellApplication {
    name = "llama-swap-unload";
    runtimeInputs = [pkgs.systemd pkgs.coreutils pkgs.gawk];
    text = ''
      ${inferenceFlow}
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
    # globalTTL defaults to 0, so nothing reclaims VRAM on its own: both helpers stop
    # every active engine and the router; handoff runs a command and unload only restores the router.
    home.packages = lib.optionals cfg.active [
      pkgs.unstable.llama-swap
      handoff
      unload
    ];

    # A backend that leaves the feature list, or stays listed with its router off, leaves its
    # fragment in the config dir and nothing live is left to rewrite it. The allowlist is
    # inferred, never declared per feature; *.yml is the user's own and is never touched.
    home.activation.pruneStaleFragments = lib.mkIf cfg.active (lib.hm.dag.entryAfter ["writeBoundary"] ''
      keep=" ${routedFragments} "
      for f in "$HOME/.config/${cfg.fragmentDir}"/*.yaml; do
        [ -e "$f" ] || continue
        case "$keep" in *" $(basename "$f" .yaml) "*) ;; *) rm -f "$f" ;; esac
      done
    '');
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
