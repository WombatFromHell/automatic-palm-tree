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
  tokens = lib.strings.splitString " " (s.execOf unit);
  tokenWith = prefix: lib.findFirst (t: lib.hasPrefix prefix t) "" tokens;

  rendered = builtins.fromJSON cfg.features.llamaswap.evalConfigText;
  handoffText = s.textOf "llama-handoff" cfg;
  unloadText = s.textOf "llama-swap-unload" cfg;

  # The text both helpers must carry: each stops every active *-server@*.service
  # instance and llama-swap.service, sleeps 5, unmasks the enumerated units, and
  # restores by trap. Every stop is bounded, a survivor is SIGKILLed cgroup-wide
  # (a frozen consumer must not wedge the window), and the unmask is the
  # precondition for a masked unit returning on the BindsTo restart. The gawk
  # check is splitString + elem, not hasInfix: Nix refuses a store path in a
  # regex pattern. Each predicate takes the helper's text.
  toolPredicates = [
    (t: lib.elem "${s.pkgs.gawk}/bin" (lib.splitString ":" t))
    (t: lib.hasInfix "-server@[^ ]*\\.service" t)
    (t: lib.hasInfix "stop_unit llama-swap.service" t)
    (t: lib.hasInfix "sleep 5" t)
    (t: lib.hasInfix "systemctl --user restart llama-swap.service" t)
    (t: lib.hasInfix "systemctl --user unmask \"$unit\"" t)
    (t: lib.hasInfix "trap restore EXIT" t)
    (t: lib.hasInfix "timeout 25 systemctl --user stop" t)
    (t: lib.hasInfix "--kill-who=all" t)
  ];
in {
  # One unit, on the router's own port, reading the eval config plus every backend's fragment dir.
  testRouterUnitMergesTheEvalConfigWithTheFragmentDir = {
    expr =
      lib.hasInfix "/bin/llama-swap-router" (s.execOf unit)
      && builtins.head tokens == "${cfg.features.llamaswap.routerShim.outPath}/bin/llama-swap-router"
      && lib.hasInfix "-config=/nix/store/" (tokenWith "-config=")
      && tokenWith "-config-dir=" == "-config-dir=%h/.config/llama-swap"
      # The listen address is the option pair, not a second literal: a default change
      # moves the unit with the options, and this catches a unit that ignores them.
      && tokenWith "-listen=" == "-listen=${cfg.features.llamaswap.bindAddress}:${toString cfg.features.llamaswap.port}"
      && lib.hasInfix "-watch-config" (s.execOf unit)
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
    # Handoff-only: a unit that still will not stop refuses the command rather
    # than running against held VRAM, and it runs the caller's command.
    expr =
      builtins.all (p: p handoffText) toolPredicates
      && lib.hasInfix "[ \"$stop_failed\" -eq 0 ]" handoffText
      && lib.hasInfix "\"$@\"" handoffText;
    expected = true;
  };

  testRouterHostShipsTheUnloadTool = {
    expr =
      s.hasPkg cfg.home.packages "llama-swap-unload"
      && builtins.all (p: p unloadText) toolPredicates
      && !lib.hasInfix "\"$@\"" unloadText;
    expected = true;
  };
}
