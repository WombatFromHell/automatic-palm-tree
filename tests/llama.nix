# nix-unit attributes for hm-llama: what the options become, and what the feature contributes to the
# shared llama-swap router (features/hm-llamaswap). The models live in a userspace file eval cannot
# see, so what Nix ships is the fragment writer -- asserted as the text it runs, which builds only
# the shell wrapper, not the server -- plus the derivation's own cmake flags and source.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  # The router is a separate feature: hm-llama only contributes the fragment writer.
  cfg = s.hmCfg (s.fixtureHost false ["hm-llama" "hm-llamaswap"] {
    llama.router.enable = true;
  });
  server =
    lib.findFirst (p: s.pkgName p == "llama-cpp") (throw "no llama-cpp package") cfg.home.packages;
  cmakeFlags = toString server.drvAttrs.cmakeFlags;
  # The source is the `llama` tack pin, not nixpkgs' own fetched tree.
  srcIsPin = server.drvAttrs.src != pkgs.unstable.llama-cpp.drvAttrs.src;

  # The script the refresh unit runs, straight off the derivation: reading the built wrapper would
  # realize the llama.cpp the script names, and eval cannot turn an unrealized store path into a
  # string.
  writer =
    lib.findFirst
    (p: s.pkgName p == "llama-router-config")
    (throw "no fragment writer")
    cfg.home.packages;
  writerText = writer.drvAttrs.text;

  # The keep program llama-swap runs as cmd, and the runner the unit execs -- both straight off the
  # derivation, so nothing realizes the llama.cpp the runner names.
  keep =
    lib.findFirst
    (p: s.pkgName p == "llama-router-keep")
    (throw "no keep program")
    cfg.home.packages;
  keepText = keep.drvAttrs.text;
  runner =
    lib.findFirst
    (p: s.pkgName p == "llama-server-run")
    (throw "no server runner")
    cfg.home.packages;
  runnerText = runner.drvAttrs.text;

  # The same feature with the router not enabled: nothing router-shaped ships.
  offCfg = s.hmCfg (s.fixtureHost false ["hm-llama"] {});

  # The same feature with the router enabled but hm-llamaswap not listed: refused at eval.
  noRouterCfg = s.hmCfg (s.fixtureHost false ["hm-llama"] {llama.router.enable = true;});

  # _package.nix takes the shared ccache plumbing as a callPackage argument, exactly as
  # _server.nix supplies it -- this variant must supply it too.
  flags = s.unstablePackage "llama" {
    llama-cpp = pkgs.unstable.llama-cpp;
    ccacheLib = import ../lib/ccache.nix {inherit lib;};
  };
in {
  # The card is reached through Vulkan, and nothing else: no HIP, no CUDA, no BLAS. The CPU backend
  # stays (KV offload and the ops Vulkan lacks need it), but as one x86_64 build plus every ISA
  # variant dispatchable at runtime, loaded as dlopen()ed libraries -- upstream's own
  # .devops/vulkan.Dockerfile flags.
  testVulkanIsTheOnlyGpuBackendAndCpuStaysDispatchable = {
    expr =
      lib.hasInfix "-DGGML_VULKAN:BOOL=TRUE" cmakeFlags
      && lib.hasInfix "-DGGML_NATIVE:BOOL=FALSE" cmakeFlags
      && lib.hasInfix "-DGGML_CPU_ALL_VARIANTS:BOOL=TRUE" cmakeFlags
      && lib.hasInfix "-DGGML_BACKEND_DL:BOOL=TRUE" cmakeFlags
      && lib.hasInfix "-DGGML_BACKEND_DIR:STRING=" cmakeFlags
      && ! lib.hasInfix "-DGGML_HIP:BOOL=TRUE" cmakeFlags
      && ! lib.hasInfix "-DGGML_CUDA:BOOL=TRUE" cmakeFlags
      && lib.hasInfix "vulkan-loader" (toString server.drvAttrs.buildInputs)
      && lib.hasInfix "spirv-headers" (toString server.drvAttrs.buildInputs)
      && lib.hasInfix "shaderc" (toString server.drvAttrs.nativeBuildInputs);
    expected = true;
  };

  # The tree is the `llama` pin's tarball at the rev that carries the qwen4 arch, fetched at build
  # time (fetch_mode = "build"), so eval downloads nothing.
  testBuildsThePinnedUpstreamTree = {
    expr =
      srcIsPin
      && s.pinsToml.inputs.llama.frozen == "74e7f44650e264c311e777cd894e24f9847dc050"
      && s.pinsToml.inputs.llama.url
      == "github:ggml-org/llama.cpp?rev=74e7f44650e264c311e777cd894e24f9847dc050"
      && s.pinsToml.inputs.llama.fetch_mode == "build"
      && ! lib.hasInfix "apply-all.sh" (server.drvAttrs.patchPhase or "");
    expected = true;
  };

  # The pin's tarball has no git, so the build info is stated from the pin: `llama-server --version`
  # and `/props` must say 74e7f4465 / 12969, not nixpkgs' own commit and build number.
  testBuildInfoNamesThePin = {
    expr =
      lib.hasInfix "-DLLAMA_BUILD_COMMIT:STRING=74e7f4465" cmakeFlags
      && lib.hasInfix "-DLLAMA_BUILD_NUMBER:STRING=12969" cmakeFlags
      && ! lib.hasInfix "-DLLAMA_BUILD_NUMBER:STRING=12359" cmakeFlags
      && ! lib.hasInfix "b1b770d" cmakeFlags;
    expected = true;
  };

  # The chat UI is built from ui/apps/chat in this tree, npm-deps hashed from that app's own
  # package-lock.json. A fake hash would fail the build, so it is asserted against the derivation.
  testWebUiIsBuiltFromTheChatApp = {
    expr =
      server.drvAttrs.npmRoot
      == "ui/apps/chat"
      && server.drvAttrs.npmDepsHash != lib.fakeHash
      && lib.hasInfix "ui/apps/chat" (server.drvAttrs.preConfigure or "")
      && lib.hasInfix "LLAMA_BUILD_NUMBER=12969" (server.drvAttrs.preConfigure or "")
      && lib.hasInfix "npm run build" (server.drvAttrs.preConfigure or "")
      && lib.any (d: lib.hasPrefix "nodejs" (d.name or "")) server.drvAttrs.nativeBuildInputs;
    expected = true;
  };

  # ctest downloads models, so the suite is off; the offline proof is the install check instead:
  # the binary names the pin's commit, the Vulkan backend is an ELF library the loader can dlopen(),
  # and the driver wrapper is baked into the executables without touching the .so files next to them.
  testOfflineInstallCheckReplacesCtest = {
    expr =
      server.drvAttrs.doCheck
      == false
      && lib.hasInfix "libggml-vulkan" (server.drvAttrs.installCheckPhase or "")
      && lib.hasInfix "7f454c46" (server.drvAttrs.installCheckPhase or "")
      && lib.hasInfix "LD_LIBRARY_PATH" (server.drvAttrs.installCheckPhase or "")
      && lib.hasInfix "*.so)" server.drvAttrs.postFixup
      && lib.hasInfix "74e7f4465" (server.drvAttrs.installCheckPhase or "");
    expected = true;
  };

  # The derivation is the one the feature ships, called exactly as production calls it.
  testFeaturePackageIsTheVulkanDerivation = {
    expr = flags.drvAttrs.src == server.drvAttrs.src && flags.pname == "llama-cpp";
    expected = true;
  };

  # What the writer hands llama-swap: the server by store path (a userspace cmd naming a bare
  # `llama-server` would depend on the unit's PATH, which does not carry the home profile), llama.cpp's
  # `serve` subcommand (`llama` is a dispatcher and rejects `llama --port ...`), this feature's own
  # port rather than llama-swap's `${PORT}`, the proxy aimed at whichever port the cmd carries, and
  # `models` alone -- a second source for a top-level scalar is a merge error. It drops the fragment
  # What the writer hands llama-swap: cmd is the keep program (a program that starts a unit and exits
  # reads as "upstream command exited prematurely"), cmdStop stops that unit, the proxy is aimed at
  # this feature's port or the entry's own --port, and `models` alone -- a second source for a
  # top-level scalar is a merge error. It drops the fragment when models.json is gone and rewrites
  # only when the rendered list changed, because a reload unloads the model that is serving.
  testFragmentWriterHandsTheKeepProgramAndTheUnitStop = {
    expr =
      lib.hasInfix "llama-router-keep" writerText
      && lib.hasInfix "--user stop llama-server@" writerText
      && lib.hasInfix "--argjson port 9933" writerText
      && lib.hasInfix "--arg bind 127.0.0.1" writerText
      && lib.hasInfix "index(\"--port\")" writerText
      && lib.hasInfix "$dir/llama.yaml" writerText
      && lib.hasInfix "{models:" writerText
      && lib.hasInfix "nocaps" writerText
      && lib.hasInfix "rm -f \"$out\"" writerText
      && ! lib.hasInfix "\${PORT}" writerText;
    expected = true;
  };

  # The router must report each model's context: llama-swap's auto-discovery cannot fill the field
  # on this host (the custom llama pin does not expose n_ctx through /props, and strata's Terminal
  # is not a discoverable server type), so the writer extracts the size from each entry's own args
  # and emits it as capabilities.context. Zero reads as unset, so a missing or invalid size omits
  # the key rather than emitting 0.
  testFragmentDeclaresTheContextCapability = {
    expr =
      lib.hasInfix "ctxof" writerText
      && lib.hasInfix "--ctx-size" writerText
      && lib.hasInfix "capabilities" writerText
      && lib.hasInfix "context:" writerText
      && lib.hasInfix "> 0" writerText;
    expected = true;
  };

  # The server is a template unit, not llama-swap's direct child: its own journal, a cgroup systemd
  # can kill, no start timeout (a GGUF read takes minutes), control-group stop, and BindsTo the router
  # because llama-swap does not run cmdStop on SIGTERM. The keep program holds llama-swap's child open
  # for the unit's lifetime, and the runner renders models.json into `llama serve` with the writer's
  # --port rule, so the unit and the proxy always agree on the port. The driver path is the
  # derivation's own wrapper, not the unit's, so a shell run of `llama-server` sees the card too.
  testServerRunsAsATemplateUnit = {
    expr =
      cfg.systemd.user.services."llama-server@".Service.ExecStart
      == ["${lib.getExe runner} %i"]
      && cfg.systemd.user.services."llama-server@".Service.TimeoutStartSec
      == 0
      && cfg.systemd.user.services."llama-server@".Service.TimeoutStopSec
      == 20
      && cfg.systemd.user.services."llama-server@".Service.KillMode
      == "control-group"
      && cfg.systemd.user.services."llama-server@".Unit.BindsTo
      == ["llama-swap.service"]
      && cfg.systemd.user.services."llama-server@".Unit.After
      == ["llama-swap.service"]
      && lib.hasInfix "wrapProgram" server.drvAttrs.postFixup
      && lib.hasInfix "LD_LIBRARY_PATH" server.drvAttrs.postFixup
      && builtins.all
      (e: ! lib.hasInfix "LD_LIBRARY_PATH" e)
      (cfg.systemd.user.services."llama-server@".Service.Environment or [])
      && lib.hasInfix "serve --port" runnerText
      && lib.hasInfix "systemctl --user start" keepText
      && lib.hasInfix "is-active -q" keepText;
    expected = true;
  };

  # hm-llama owns no listener and no models file: the shared llama-swap.service is the only thing
  # listening, models.json is userspace data this feature only reads, its server is a template unit
  # nothing installs (an empty %i would start it), and its own units run before the router so the
  # fragment is there when the merge is read.
  testShipsNoListenerAndOwnsNoModelsFile = {
    expr =
      cfg.systemd.user.services.llama-router-refresh.Service.Type
      == "oneshot"
      && cfg.systemd.user.services.llama-router-refresh.Unit.Before
      == ["llama-swap.service"]
      && cfg.systemd.user.paths.llama-router-config.Path.PathModified
      == "${cfg.home.homeDirectory}/.config/llama"
      && ! builtins.hasAttr "llama-server" cfg.systemd.user.services
      && ! builtins.hasAttr ".config/llama/models.json" cfg.home.file
      && builtins.hasAttr "llama-swap" cfg.systemd.user.services;
    expected = true;
  };

  # A host that enables the router without listing hm-llamaswap is refused: its writer would fill
  # a fragment dir nothing reads.
  testModelsWithoutTheRouterAreRefused = {
    expr = noRouterCfg.home.packages;
    expectedError = {
      type = "ThrownError";
      msg = "\"hm-llama\" needs \"hm-llamaswap\" in the host's feature list";
    };
  };

  # Registering with the router is the opt-in, the feature list is not: a router nobody enabled
  # ships no units, no path watcher and no router wiring, and the server still ships.
  testRouterDisabledShipsNoUnits = {
    expr =
      (offCfg.systemd.user.services.llama-router-refresh or null)
      == null
      && (offCfg.systemd.user.services."llama-server@" or null) == null
      && (offCfg.systemd.user.paths.llama-router-config or null)
      == null
      && !s.hasPkg offCfg.home.packages "llama-router-config"
      && !s.hasPkg offCfg.home.packages "llama-router-keep"
      && !s.hasPkg offCfg.home.packages "llama-server-run"
      && s.hasPkg offCfg.home.packages "llama-cpp";
    expected = true;
  };

  # The shared ccache plumbing (lib/ccache.nix) on the Vulkan path: one bucket named after the
  # package, objects group-readable, and both launchers reaching cmake -- CXX alone would leave every
  # .cu-equivalent translation unit uncached. The guard runs before configure so an unbuilt bucket
  # warns instead of failing the build.
  testLlamaCcachePlumbing = {
    expr = {
      bucket = server.drvAttrs.CCACHE_DIR == "/nix/var/cache/ccache/llama";
      umask = server.drvAttrs.CCACHE_UMASK == "007";
      cap = server.drvAttrs.CCACHE_MAXSIZE == "4Gi";
      cxxLauncher = lib.hasInfix "-DCMAKE_CXX_COMPILER_LAUNCHER=ccache" cmakeFlags;
      cLauncher = lib.hasInfix "-DCMAKE_C_COMPILER_LAUNCHER=ccache" cmakeFlags;
      toolOnPath = lib.hasInfix "ccache" (toString server.drvAttrs.nativeBuildInputs);
      guardWarnsFirst = lib.hasPrefix "if ! command -v ccache" (server.drvAttrs.preConfigure or "");
    };
    expected = {
      bucket = true;
      umask = true;
      cap = true;
      cxxLauncher = true;
      cLauncher = true;
      toolOnPath = true;
      guardWarnsFirst = true;
    };
  };
}
