# The pieces every backend shares with the llama-swap router: the keeper its fragment names as cmd,
# the unit its engine runs as, the wiring that keeps the fragment current, and the config tail a
# contributing module ends with. Handed to feature modules through the builders' specialArgs
# (lib/builders.nix `inputArgs`), the way fsLib is, so a backend stays a self-contained directory.
{lib}: rec {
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
        unit="${lib.removeSuffix "@" unit}@''${inst}.service"
        if ! systemctl --user start "$unit"; then
          # Measured against the pinned binary: llama-swap keeps its child's output to itself, so
          # the refusal has to reach the journal itself to sit next to the 500 it explains.
          echo "${name}: model ''${inst} did not load: ''${unit}" | systemd-cat -t "${name}" -p err
          exit 1
        fi
        while systemctl --user is-active -q "$unit"; do sleep 1; done
      '';
    };

  # Shared fragment writer for repo and radiance routing policies. Repo documents use YAML/JSON,
  # skip bad documents, reject duplicate stems, and emit path-free commands. Radiance selects its
  # native .yml/.yaml policy, including runConfigs and its existing output/rewrite behavior.
  mkFragmentWriter = {
    pkgs,
    name,
    fragmentDir,
    portDefault,
    extraArgs ? [],
    ttl,
    maxTokens ? null,
    format ? "repo",
    extraDocs ? null,
    # Repo writers pass bare names: mkRouterConfig puts the keeper on PATH while the
    # router is on, and the fragment asserts that contract (tests/inference-router.nix).
    # Radiance passes absolute store paths instead -- its units are started by
    # llama-swap without relying on that PATH. `unit` is always explicit (the
    # instance-free name; the "@" is this helper's -- mkKeeper, this writer, and
    # mkServerUnit all strip a trailing "@" and append their own, so a caller
    # cannot ship one without the other or double it.
    keep ? "${name}-router-keep",
    systemctl ? "systemctl",
    unit,
  }: let
    python = pkgs.python3.withPackages (ps: [ps.pyyaml]);
    extraDocsText =
      if extraDocs == null
      then "{}"
      else builtins.readFile extraDocs;
  in
    pkgs.writeShellApplication {
      name = "${name}-router-config";
      text = ''
        base="''${XDG_CONFIG_HOME:-$HOME/.config}"
        exec ${python}/bin/python3 ${./inference-router.py} --write-fragment \
          --config-dir "$base/${name}" \
          --out-path "$base/${fragmentDir}/${name}.yaml" \
          --port-default ${toString portDefault} \
          --keep ${lib.escapeShellArg keep} \
          --systemctl ${lib.escapeShellArg systemctl} \
          --unit "${lib.removeSuffix "@" unit}@" \
          --ttl ${toString ttl} \
          --format ${lib.escapeShellArg format} \
          --extra-docs ${lib.escapeShellArg extraDocsText} \
          ${
          if maxTokens == null
          then ""
          else "--default-max-tokens ${toString maxTokens}"
        } \
          ${lib.escapeShellArgs (lib.concatMap (arg: ["--extra-arg=${arg}"]) extraArgs)} \
          --name "${name}-router-config"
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
    "${lib.removeSuffix "@" unit}@" = {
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
        # SIGTERM, then (the host's abort drop-in) SIGABRT, then SIGKILL, control-group taking the
        # engine's children too -- 5 s per phase, so a hung engine is dead within ~15 s of any
        # stop and recoverable with `systemctl --user restart ${unit}@<model>.service`, and
        # llama-swap never learns about it: the unit keeps serving, or the next request reloads it.
        TimeoutStopSec = 5;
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

  # The routed model's document -- one JSON file per instance -- becomes the served process's
  # argv and environment here, so every backend serving documents the same way shares the
  # parsing at its first copy (ADR-9274). The wrapper reads <configDir>/<instance>.json
  # (overridable through configDirEnv), requires .model, resolves .port (a positive int, else
  # portDefault -- the fragment writer's rule, so proxy and listener cannot drift), guards
  # .serveArgs to an array, expands "engine:<path>" tokens against the exec target's own
  # directory (engineEnvVar names it), guards .env to an object and exports each entry into
  # the served process, then execs execCmd with --model/--port, the document's serveArgs, and
  # extraArgs. setup runs before the document is parsed (the feature's required-env checks);
  # preExec runs just before exec (library-path exports the document parsing must not affect).
  mkDocServer = {
    pkgs,
    name,
    configDirEnv,
    configDir,
    portDefault,
    engineEnvVar,
    commandArgs ? [],
    extraArgs ? [],
    setup ? "",
    preExec ? "",
    runtimeInputs ? [],
  }: let
    python = pkgs.python3.withPackages (ps: [ps.pyyaml]);
  in
    pkgs.writeShellApplication {
      inherit name;
      # Caller inputs first: e.g. Pyroclast's Pillow interpreter must win `python3` on PATH for
      # the engine; the app itself runs by absolute path below.
      runtimeInputs = runtimeInputs ++ [python];
      text = ''
        inst="''${1:?usage: ${name} <instance>}"
        ${setup}
        # The hook is data for the app; its expansions must not run in this launcher.
        # shellcheck disable=SC2016
        exec ${python}/bin/python3 ${./inference-router.py} \
          --config-dir "''${${configDirEnv}:-${configDir}}" \
          --port-default ${toString portDefault} \
          --engine-dir "''${${engineEnvVar}%/*}" \
          --engine "''${${engineEnvVar}}" \
          --pre-exec ${lib.escapeShellArg preExec} \
          --shell ${lib.getExe pkgs.bash} \
          ${lib.escapeShellArgs (lib.concatMap (arg: ["--command-arg=${arg}"]) commandArgs)} \
          ${lib.escapeShellArgs (lib.concatMap (arg: ["--extra-arg=${arg}"]) extraArgs)} \
          "$inst"
      '';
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

  # The config tail every router-contributing module ends with: the keeper and the fragment writer
  # on PATH while the router is on, the writer exported for suites and smoke.sh, the refresh
  # service and path unit that keep the fragment current, and the assertion that refuses a host
  # listing the backend without hm-llamaswap. The caller builds the two packages and passes them
  # in.
  # `router` is the hm-llamaswap config; the message names the feature's own option path.
  mkRouterConfig = {
    name,
    enable,
    router,
    routerKeep,
    fragmentWriter,
    refreshDescription,
    watchDescription,
    watchDir,
    assertionMessage,
  }: let
    wiring = mkRouterWiring {
      inherit name refreshDescription watchDescription watchDir;
      execStart = lib.getExe fragmentWriter;
    };
  in {
    # The keeper and the writer are on PATH so a refresh is a command, not a restart. The writer
    # is also exported as an option so suites and smoke.sh can run it without installing it.
    home.packages = lib.optionals enable [routerKeep fragmentWriter];
    features.${name}.fragmentWriter = fragmentWriter;
    systemd.user.services = lib.mkIf enable wiring.services;
    systemd.user.paths = lib.mkIf enable wiring.paths;
    # The backend contributes models to a router it does not own, so a host that lists only it
    # has models nothing renders -- a config error, not a silently missing router.
    assertions = lib.mkIf enable [
      {
        assertion = router.active;
        message = assertionMessage;
      }
    ];
  };

  # The repo-format router a backend contributes with: keeper, fragment
  # writer, and config tail all derived from the feature name, so the
  # callers differ in one argument. Radiance stays on mkRouterConfig --
  # its format, extraDocs and absolute paths are radiance-only.
  mkRepoRouter = {
    lib,
    config,
    pkgs,
    inferenceRouter,
    name,
  }: let
    cfg = config.features.${name};
    router = config.features.llamaswap;
    routerKeep = inferenceRouter.mkKeeper {
      inherit pkgs;
      name = "${name}-router-keep";
      unit = "${name}-server";
    };
    fragmentWriter = inferenceRouter.mkFragmentWriter {
      inherit pkgs name;
      inherit (router) fragmentDir;
      portDefault = cfg.serverPort;
      extraArgs = cfg.extraServeArgs;
      ttl = cfg.router.ttl;
      inherit (cfg) maxTokens;
      unit = "${name}-server";
    };
  in
    inferenceRouter.mkRouterConfig {
      inherit name router routerKeep fragmentWriter;
      enable = cfg.router.enable;
      refreshDescription = "Render ${name}'s llama-swap fragment";
      watchDescription = "Watch ${name}'s config dir for new models";
      watchDir = "%h/.config/${name}";
      assertionMessage = ''
        features.${name}.router.enable needs "hm-llamaswap" in the host's feature list:
        ${name} contributes its model to the router, and nothing renders it without hm-llamaswap.
      '';
    };
}
