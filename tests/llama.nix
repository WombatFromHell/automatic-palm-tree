# nix-unit attributes for hm-llama: what the options become, and what the feature contributes to the
# shared llama-swap router (features/hm-llamaswap). Nothing is built -- the entry is eval data the
# router renders into its config file, so the suite asserts on the rendered text the router exports
# (reading the store file would compile the server it names), plus the derivation's own cmake flags
# and source.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  gguf = "/var/mnt/data1/vllm/models/Qwen3.8-27B-GSQ-RCO-IQ3_XXS-mtp.gguf";

  # The router is a separate feature: hm-llama only contributes the entry.
  cfg = s.hmCfg (s.fixtureHost false ["hm-llama" "hm-llamaswap"] {
    llama.models.qwen3-8-27b = {
      inherit gguf;
      args = ["--ctx-size" "131072" "--n-gpu-layers" "99" "--cache-type-k" "q4_0" "--kv-unified"];
      ttl = 60;
    };
  });

  server =
    lib.findFirst (p: s.pkgName p == "llama-cpp") (throw "no llama-cpp package") cfg.home.packages;
  cmakeFlags = server.drvAttrs.cmakeFlags;
  # The source is the `llama` path pin -- the userspace checkout -- not nixpkgs' own fetched tree.
  srcIsPin = server.drvAttrs.src != pkgs.unstable.llama-cpp.drvAttrs.src;
  # The whole config the router is handed. Eval cannot parse or print a string that names a store
  # path, so it is compared as text: one comparison covers the cmd, the ttl, the absence of cmdStop,
  # and the router's own scalars.
  expectedConfig = builtins.toJSON {
    models = {
      qwen3-8-27b = {
        cmd = "${lib.getExe server} --port \${PORT} --model ${gguf} --ctx-size 131072 --n-gpu-layers 99 --cache-type-k q4_0 --kv-unified";
        ttl = 60;
      };
    };
    healthCheckTimeout = 300;
    globalTTL = 0;
  };

  # A host with no model contributes nothing: no entry, no llama-swap, but the server stays on PATH.
  offCfg = s.hmCfg (s.fixtureHost false ["hm-llama"] {});

  # The refusal is the derivation's own, so it is proved by forcing the package, not by reading an
  # option. tryEval catches the throw; a build that evaluated would be the failure.
  refused = lib.tryEval (lib.getExe'
    (s.unstablePackage "llama" {
      llama-cpp = pkgs.unstable.llama-cpp;
      gpuTargets = [];
    })
    "llama-server");
in {
  # The card is named once, and the default is the card this host has.
  testGpuTargetsDefaultNamesBothRdna4Architectures = {
    expr = cfg.features.llama.gpuTargets == ["gfx1200" "gfx1201"];
    expected = true;
  };

  # gpuTargets is the whole GPU interface: it reaches both GPU_TARGETS (the fork's knob, which also
  # records the arch list the backend library serves) and CMAKE_HIP_ARCHITECTURES, and HIP is the
  # only backend -- a build without it would run the GGUFs on CPU. Each arch is a separate kernel
  # compile, so the list is what keeps the build short; no CPU variants are built either.
  testHipBackendCompilesForTheNamedArchitectures = {
    expr =
      lib.hasInfix "-DGGML_HIP:BOOL=TRUE" (toString cmakeFlags)
      && lib.hasInfix "-DGPU_TARGETS=gfx1200;gfx1201" (toString cmakeFlags)
      && lib.hasInfix "-DCMAKE_HIP_ARCHITECTURES:STRING=gfx1200;gfx1201" (toString cmakeFlags)
      && ! lib.hasInfix "-DGGML_CPU_ALL_VARIANTS:BOOL=TRUE" (toString cmakeFlags)
      && lib.hasInfix "-DGGML_BACKEND_DL:BOOL=TRUE" (toString cmakeFlags)
      && lib.hasInfix "clr" (toString server.drvAttrs.buildInputs);
    expected = true;
  };

  # The tree is the RDNA release, cut from two pins: upstream at the release's base commit plus that
  # tag's default blocks, applied by the release's own scripts/apply-all.sh after every block's
  # sha256 is checked against release.json. Both pins fetch at build time, so eval downloads nothing,
  # and the web UI's npm build is skipped, so nodejs is not a build input.
  testBuildsTheRdnaReleaseFromItsTwoPins = {
    expr =
      srcIsPin
      && s.pinsToml.inputs.llama.url
      == "github:ggml-org/llama.cpp?rev=81a22ceb7bf3026860664cc08d8918849c7ad65d"
      && s.pinsToml.inputs.llama-rdna.url
      == "github:stew675/llama-cpp-rdna-boosts?ref=v18-81a22ceb7-r416"
      && s.pinsToml.inputs.llama.fetch_mode == "build"
      && s.pinsToml.inputs.llama-rdna.fetch_mode == "build"
      && lib.hasInfix "release.json" (server.drvAttrs.patchPhase or "")
      && lib.hasInfix "apply-all.sh" (server.drvAttrs.patchPhase or "")
      && server.drvAttrs.preConfigure == ""
      && lib.hasInfix "-DLLAMA_BUILD_COMMIT:STRING=81a22ceb7" (toString cmakeFlags)
      && ! lib.hasInfix "-DLLAMA_BUILD_NUMBER:STRING=12359" (toString cmakeFlags)
      && lib.filter
      (d: lib.hasPrefix "nodejs" (d.name or "") || (d.name or "") == "npm-config-hook")
      server.drvAttrs.nativeBuildInputs
      == [];
    expected = true;
  };

  # An empty list is a build for the wrong card, so it must be refused rather than silently built.
  testEmptyGpuTargetsIsRefused = {
    expr = ! refused.success;
    expected = true;
  };

  # The entry hm-llama hands the router: llama-swap's cmd is the whole command line, `${PORT}` is
  # what makes its default proxy correct, and the server is named by store path -- unlike hm-strata's
  # fragment, there is no PATH to resolve it through. No cmdStop: llama-swap kills the child it
  # forked.
  testContributesOneEntryToTheSharedRouter = {
    expr = cfg.features.llamaswap.evalConfigText == expectedConfig;
    expected = true;
  };

  # One router on the host: hm-llama ships no unit and no config file of its own, so the shared
  # llama-swap.service is the only thing listening.
  testShipsNoUnitAndNoConfigFileOfItsOwn = {
    expr =
      ! builtins.hasAttr "llama-router" cfg.systemd.user.services
      && ! builtins.hasAttr ".config/llama/models.json" cfg.home.file
      && builtins.hasAttr "llama-swap" cfg.systemd.user.services;
    expected = true;
  };

  # No model means nothing to route: no entry contributed, no llama-swap on PATH, but the server is,
  # so a shell run still works.
  testNoRouterWithoutModels = {
    expr =
      offCfg.features.llamaswap.models
      == {}
      && ! s.hasPkg offCfg.home.packages "llama-swap"
      && s.hasPkg offCfg.home.packages "llama-cpp";
    expected = true;
  };
}
