# 'xilo': the CLI from the release asset .tack pins (see ./_package.nix), plus the credential
# wrapper that takes a credsctl record.
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile → "hm-xilo"), like
# every other feature — the feature list is the gate, no extra enable flag.
#
# Upstream's homeModules is not imported: it declared programs.xilo.{enable,package,settings} and
# installed cfg.package. The settings option writes $XDG_CONFIG_HOME/xilo/xilo.yaml for
# `xilo serve`, no host here sets it, and the package is what this module ships anyway.
{pkgs, ...} @ args: let
  # `cli` is deliberately NOT a declared parameter: the module system resolves every declared one
  # from _module.args and ignores its default, so hosts (hosts/methyl-base/*) would fail on a
  # missing `cli`. tests/shellwrap.nix passes a stub instead, so that guard builds the shipped
  # wrapper without fetching the asset. Parenthesised: application binds tighter than `or`, so
  # without them the `{}` of callPackage would be applied to the pin.
  cli = args.cli or (pkgs.callPackage ./_package.nix {});
  # Credential wrapper for the commands that need a token: XILO_URL/XILO_CACHE/XILO_TOKEN come
  # from credsctl records when there is one (a variable you exported yourself wins), otherwise
  # your environment is passed through and xilo's saved profile authenticates. It execs the CLI by
  # store path rather than through PATH, which would find the wrapper itself. Plain `xilo` is the
  # release binary beside it, untouched, so upstream behaviour stays available and nothing is
  # shadowed.
  wrapped = pkgs.writeShellApplication {
    name = "xilo-wrapped";
    # The script lives beside this file so it is testable on its own (tests/xilo.bats); the
    # marker is where the store path goes.
    text = builtins.replaceStrings ["__XILO_PROGRAM__"] ["${cli}/bin/xilo"] (builtins.readFile ./xilo.sh);
  };
in {
  home.packages = [cli wrapped];
}
