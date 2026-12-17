# The pieces every backend shares with the llama-swap router: the keeper its fragment names as cmd,
# the unit its engine runs as, and the wiring that keeps the fragment current. Handed to feature
# modules through the builders' specialArgs (lib/builders.nix `inputArgs`), the way fsLib is, so a
# backend stays a self-contained directory.
{lib}: {
  # llama-swap fork/execs cmd and watches that child, so a program that starts a unit and exits
  # reads as "upstream command exited prematurely": this holds the child open for the unit's whole
  # lifetime. runtimeInputs puts systemctl on the PATH the generated script gets.
  #
  # A fragment outlives the run configs that wrote it, so a listed model can name a unit that no
  # longer exists. `start` is the check -- systemd fails it for an unknown instance -- and the
  # refusal names the model and the unit, which neither systemd's own message nor llama-swap's
  # report of an empty child exit does.
  mkKeeper = {
    pkgs,
    name,
    unit,
  }:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [pkgs.systemd];
      text = ''
        inst="''${1:?the model name is the unit instance}"
        unit="${unit}''${inst}.service"
        if ! systemctl --user start "$unit"; then
          # Measured against the pinned binary: llama-swap keeps its child's output to itself, so
          # the refusal has to reach the journal itself to sit next to the 500 it explains.
          echo "${name}: model ''${inst} did not load: ''${unit}" | systemd-cat -t "${name}" -p err
          exit 1
        fi
        while systemctl --user is-active -q "$unit"; do sleep 1; done
      '';
    };

  # The per-model unit every backend's engine runs as: one instance per model, started and stopped
  # by llama-swap. No Install -- enabling a template on default.target would run it with an empty
  # %i. `unit` is the instance-free name; the "@" and the " %i" are this helper's, so a caller
  # cannot ship one without the other.
  mkServerUnit = {
    unit,
    description,
    exe,
    env,
    router,
    memlock ? true,
  }: {
    "${unit}@" = {
      Unit = {
        Description = "${description} (%i)";
        # llama-swap does not run cmdStop on SIGTERM (verified against the pinned binary), so any
        # router stop, restart, home-manager switch, or crash would otherwise leave this engine
        # holding VRAM. BindsTo stops this unit whenever llama-swap leaves the active state for any
        # reason (PartOf would miss a crash or a clean self-exit), and propagates restarts too.
        # After orders startup so the bind does not see the router as not-yet-active, and makes this
        # unit stop first on shutdown. Only when the router is on this host: a standalone backend
        # has no such unit.
        BindsTo = lib.mkIf router.active ["llama-swap.service"];
        After = lib.mkIf router.active ["llama-swap.service"];
      };
      Service = {
        Environment = env;
        ExecStart = "${exe} %i";
        # The engines that mlock resident weights fail to lock past the ulimit without this, and
        # fall back to slower paths; the pin holds them well past it. llama.cpp's mlock is opt-in,
        # so it does not ask.
        LimitMEMLOCK = lib.mkIf memlock "infinity";
        # Type=simple, so systemd times nothing between start and active: a model read that takes
        # minutes is not killed by the 90 s start timeout. Kept explicit rather than inherited.
        TimeoutStartSec = 0;
        # SIGTERM then SIGKILL, control-group taking the engine's children too, so a hung engine is
        # recoverable with `systemctl --user restart ${unit}@<model>.service` and llama-swap never
        # learns about it: the unit keeps serving, or the next request reloads it.
        TimeoutStopSec = 20;
        KillMode = "control-group";
        # Background work yields to the session. MemoryZSwapMax is the one that matters: zswap's
        # pool is bounded, and an arena map of model weights filling it evicts the desktop's own
        # compressed pages, so the weights go to the swapfile instead -- slower for the engine,
        # cheaper for the session. The CPU and IO shares do the same under contention.
        MemoryZSwapMax = 0;
        CPUWeight = 50;
        IOWeight = 50;
      };
    };
  };

  # The wiring that turns a backend's config directory into router fragments: a oneshot that
  # regenerates the fragment, and a path unit that re-runs it when the configs change. `name` is the
  # feature's unit prefix, `watchDir` the directory whose edits re-run the refresh. The caller
  # supplies the enable guard, since only it knows its own option.
  mkRouterWiring = {
    name,
    refreshDescription,
    watchDescription,
    watchDir,
    execStart,
  }: let
    refresh = "${name}-router-refresh.service";
  in {
    services."${name}-router-refresh" = {
      Unit.Description = refreshDescription;
      # Fragments persist under the config dir, but they go stale while the router is down (the
      # backend rewrites its configs): the refresh must run before llama-swap reads the merge, and
      # it comes back whenever the router does. WantedBy plus Before, so the fragment is there when
      # the merge is read and the refresh returns with the router.
      Install.WantedBy = ["llama-swap.service"];
      Unit.Before = ["llama-swap.service"];
      Service = {
        Type = "oneshot";
        ExecStart = execStart;
      };
    };

    paths."${name}-router-config" = {
      Unit.Description = watchDescription;
      Install.WantedBy = ["default.target"];
      Path = {
        # The directory, not a glob: PathExistsGlob re-checks the glob after every trigger, so a
        # directory that already holds configs restarts the refresh until the start limit fails the
        # path unit. PathModified fires on create and modify and does not re-check.
        PathModified = watchDir;
        Unit = refresh;
      };
    };
  };
}
