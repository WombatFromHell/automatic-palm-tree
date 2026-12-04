# nix-unit attributes for hm-llamaswap: the router's own schema and unit. Nothing is built -- the
# rendered config is a store file eval writes, so the suite asserts on the rendered text the router
# exports rather than reading the file -- reading it builds every store path its cmd names.
# `-config` + `-config-dir` was checked against the pinned binary by hand (`-validate` on a main
# config plus a fragment dir, and a duplicate-key error naming the file); the gate cannot fetch
# llama-swap, so what is gated here is the shape we hand it.
let
  s = import ./support.nix;
  inherit (s) lib;

  cfg = s.hmCfg (s.fixtureHost false ["hm-llamaswap"] {
    llamaswap = {
      models = {
        alpha = {
          cmd = "llama-server --port \${PORT}";
          ttl = 60;
        };
        beta = {
          cmd = "strata-router-keep beta";
          cmdStop = "systemctl --user stop strata-server@beta.service";
          # freeform: llama-swap's own settings, which the submodule declares nothing about.
          checkEndpoint = "/health";
        };
      };
    };
  });

  unit = cfg.systemd.user.services.llama-swap;
  # home-manager's systemd options give ExecStart as a one-element list of the argument string.
  execOf = u: builtins.head u.Service.ExecStart;
  tokens = lib.strings.splitString " " (execOf unit);
  tokenWith = prefix: lib.findFirst (t: lib.hasPrefix prefix t) "" tokens;

  rendered = builtins.fromJSON cfg.features.llamaswap.evalConfigText;

  # A host that contributes models but lists no router module: nothing renders them.
  orphan = s.fixtureHost false [] {
    llamaswap.models.alpha.cmd = "llama-server --port \${PORT}";
  };
in {
  # One unit, on the router's own port, reading the eval config plus every backend's fragment dir.
  testRouterUnitMergesTheEvalConfigWithTheFragmentDir = {
    expr =
      lib.hasInfix "llama-swap" (execOf unit)
      && lib.hasInfix "-config=/nix/store/" (tokenWith "-config=")
      && tokenWith "-config-dir=" == "-config-dir=%t/llamaswap"
      && tokenWith "-listen=" == "-listen=127.0.0.1:9931"
      && lib.hasInfix "-watch-config" (execOf unit)
      && lib.hasInfix "mkdir -p %t/llamaswap" (toString unit.Service.ExecStartPre)
      && unit.Service.Restart == "always"
      && unit.Install.WantedBy == ["default.target"];
    expected = true;
  };

  # The entries a backend contributed and the scalars the router owns: both land in the one file.
  testRenderedConfigCarriesContributedEntriesAndRouterScalars = {
    expr =
      builtins.attrNames rendered.models
      == ["alpha" "beta"]
      && rendered.models.alpha.cmd == "llama-server --port \${PORT}"
      && rendered.models.alpha.ttl == 60
      && rendered.models.beta.cmdStop
      == "systemctl --user stop strata-server@beta.service"
      && rendered.healthCheckTimeout == 300
      && rendered.globalTTL == 0;
    expected = true;
  };

  # A null serialises as `cmdStop: null` / `proxy: null` and would override llama-swap's own
  # default instead of leaving it unset, so an entry only carries what it actually says.
  testNullsAreDroppedAndUndeclaredKeysPassThrough = {
    expr =
      ! builtins.hasAttr "cmdStop" rendered.models.alpha
      && ! builtins.hasAttr "proxy" rendered.models.alpha
      && rendered.models.beta.checkEndpoint == "/health";
    expected = true;
  };

  # The defaults are the host contract: clients hit 9931, fragments live in one shared dir.
  testRouterOptionsDefaultToTheHostContract = {
    expr =
      cfg.features.llamaswap.active
      && cfg.features.llamaswap.port
      == 9931
      && cfg.features.llamaswap.bindAddress
      == "127.0.0.1"
      && cfg.features.llamaswap.fragmentDir
      == "llamaswap"
      && cfg.features.llamaswap.healthCheckTimeout
      == 300
      && cfg.features.llamaswap.ttl == 0;
    expected = true;
  };

  # hm-llamaswap is the switch: a host that does not list it ships no router and no llama-swap.
  testInactiveRouterShipsNoUnitAndNoPackage = {
    expr =
      (s.hmCfg (s.fixtureHost false ["hm-strata"] {})).systemd.user.services.llama-swap
      or null
      == null
      && !s.hasPkg (s.hmCfg (s.fixtureHost false ["hm-strata"] {})).home.packages "llama-swap";
    expected = true;
  };

  # Contributing models without the renderer is a config error, not a silently empty router.
  testContributedModelsWithoutTheRouterIsRefused = {
    expr = s.hmCfg orphan;
    expectedError = {
      msg = "hm-llamaswap";
    };
  };
}
