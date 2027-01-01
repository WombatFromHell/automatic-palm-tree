# nix-unit attributes for hm-llamaswap: the router's own schema and unit. Nothing is built -- the
# rendered config is a store file eval writes, so the suite asserts on the scalars the router exports
# rather than reading the file. Models are not eval data: backends write fragments, and the gate
# cannot fetch llama-swap, so what is gated here is the shape we hand it.
# `-config` + `-config-dir` was checked against the pinned binary by hand (`-validate` on a main
# config plus a fragment dir, and a duplicate-key error naming the file).
let
  s = import ./support.nix;
  inherit (s) lib;

  cfg = s.hmCfg (s.fixtureHost false ["hm-llamaswap"] {});

  unit = cfg.systemd.user.services.llama-swap;
  # home-manager's systemd options give ExecStart as a one-element list of the argument string.
  execOf = u: builtins.head u.Service.ExecStart;
  tokens = lib.strings.splitString " " (execOf unit);
  tokenWith = prefix: lib.findFirst (t: lib.hasPrefix prefix t) "" tokens;

  rendered = builtins.fromJSON cfg.features.llamaswap.evalConfigText;
  handoffText = s.textOf "llama-handoff" cfg;
  unloadText = s.textOf "llama-swap-unload" cfg;
in {
  # One unit, on the router's own port, reading the eval config plus every backend's fragment dir.
  testRouterUnitMergesTheEvalConfigWithTheFragmentDir = {
    expr =
      lib.hasInfix "/bin/llama-swap-router" (execOf unit)
      && builtins.head tokens == "${cfg.features.llamaswap.routerShim.outPath}/bin/llama-swap-router"
      && lib.hasInfix "-config=/nix/store/" (tokenWith "-config=")
      && tokenWith "-config-dir=" == "-config-dir=%h/.config/llama-swap"
      # The listen address is the option pair, not a second literal: a default change
      # moves the unit with the options, and this catches a unit that ignores them.
      && tokenWith "-listen=" == "-listen=${cfg.features.llamaswap.bindAddress}:${toString cfg.features.llamaswap.port}"
      && lib.hasInfix "-watch-config" (execOf unit)
      && lib.hasInfix "mkdir -p %h/.config/llama-swap" (toString unit.Service.ExecStartPre)
      && unit.Service.Restart == "always"
      && unit.Install.WantedBy == ["default.target"];
    expected = true;
  };

  # The main config carries the scalars and nothing else: a fragment that set one of them would be a
  # merge error, and models arrive from the fragment dir, not from here.
  testMainConfigCarriesOnlyTheRouterScalars = {
    expr =
      builtins.attrNames rendered
      == ["globalTTL" "healthCheckTimeout"]
      # The rendered scalars are the option values, not restated literals: the default
      # contract lives in testRouterOptionsDefaultToTheHostContract, this catches a
      # render that ignores the options.
      && rendered.healthCheckTimeout == cfg.features.llamaswap.healthCheckTimeout
      && rendered.globalTTL == cfg.features.llamaswap.ttl;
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
      == "llama-swap"
      && cfg.features.llamaswap.healthCheckTimeout
      == 300
      && cfg.features.llamaswap.ttl == 0;
    expected = true;
  };

  # hm-llamaswap is the switch: a host that does not list it ships no router, no llama-swap,
  # and no handoff or unload tool.
  testInactiveRouterShipsNoUnitAndNoPackage = {
    expr =
      (s.hmCfg (s.fixtureHost false ["hm-valinor"] {})).systemd.user.services.llama-swap
      or null
      == null
      && !s.hasPkg (s.hmCfg (s.fixtureHost false ["hm-valinor"] {})).home.packages "llama-swap"
      && !s.hasPkg (s.hmCfg (s.fixtureHost false ["hm-valinor"] {})).home.packages "llama-handoff"
      && !s.hasPkg (s.hmCfg (s.fixtureHost false ["hm-valinor"] {})).home.packages "llama-swap-unload";
    expected = true;
  };
  # globalTTL is 0, so VRAM is only reclaimed on demand: the router host ships both helpers.
  # Each stops every active *-server@*.service instance and llama-swap.service, sleeps 5,
  # and restores by trap. handoff runs a command; unload does not.
  testRouterHostShipsTheHandoffTool = {
    expr =
      lib.hasInfix "-server@[^ ]*\\.service" handoffText
      && lib.hasInfix "stop_unit llama-swap.service" handoffText
      && lib.hasInfix "sleep 5" handoffText
      && lib.hasInfix "systemctl --user unmask \"$unit\"" handoffText
      && lib.hasInfix "systemctl --user restart llama-swap.service" handoffText
      && lib.hasInfix "trap restore EXIT" handoffText
      # A frozen consumer must not wedge the window: every stop is bounded, a
      # survivor is SIGKILLed cgroup-wide, and a unit that still will not stop
      # refuses the command rather than running against held VRAM.
      && lib.hasInfix "timeout 25 systemctl --user stop" handoffText
      && lib.hasInfix "--kill-who=all" handoffText
      && lib.hasInfix "[ \"$stop_failed\" -eq 0 ]" handoffText
      && lib.hasInfix "\"$@\"" handoffText;
    expected = true;
  };

  testRouterHostShipsTheUnloadTool = {
    expr =
      s.hasPkg cfg.home.packages "llama-swap-unload"
      && lib.hasInfix "-server@[^ ]*\\.service" unloadText
      && lib.hasInfix "stop_unit llama-swap.service" unloadText
      && lib.hasInfix "sleep 5" unloadText
      && lib.hasInfix "systemctl --user unmask \"$unit\"" unloadText
      && lib.hasInfix "systemctl --user restart llama-swap.service" unloadText
      && lib.hasInfix "trap restore EXIT" unloadText
      && lib.hasInfix "timeout 25 systemctl --user stop" unloadText
      && lib.hasInfix "--kill-who=all" unloadText
      && !lib.hasInfix "\"$@\"" unloadText;
    expected = true;
  };
}
