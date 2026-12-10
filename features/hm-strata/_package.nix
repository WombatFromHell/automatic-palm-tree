# 'hm-strata's engine package, thin on purpose: the patchset flake's own outputs do the work --
# engines.nix compiles the three RDNA4 ELFs (strata, strata-exl3, strata-exl3-qwen4) from its
# strata-src with nixpkgs ROCm, and cli wraps terminal/bin/strata on a nix python. This file only
# joins them into one closure ($out/bin has the engines, the runner, and src/ -> the patched tree)
# and names the runner the way strata-server.sh invokes it: `serve` subcommand included, because
# the CLI requires one while $STRATA_RUN is called with bare --config/--host/--port.
{
  lib,
  pkgs,
  stdenv,
  tackPins,
  gpuTargets,
}: let
  # The patchset repo (.tack pin `strata-exl3`, frozen) is the single source of truth for base +
  # series. Its flake is called directly -- builtins.getFlake refuses store paths -- and needs
  # only `self`, which apply.sh reads from; its own .tack lock supplies nixpkgs and the base.
  patchset = tackPins.strata-exl3;
  outputs = (import "${patchset}/flake.nix").outputs {self = patchset;};
  system = stdenv.hostPlatform.system;

  # Their engines.nix, on OUR nixpkgs: gpuTargets is the feature's whole GPU interface and must
  # reach the code objects. An empty list is refused there (HIP is the only backend shipped).
  engines = pkgs.callPackage "${patchset}/engines.nix" {
    src = outputs.packages.${system}.strata-src;
    inherit gpuTargets;
  };

  runner = pkgs.writeShellApplication {
    name = "strata-exl3-run";
    text = ''exec "${outputs.packages.${system}.cli}/bin/strata-cli" serve "$@"'';
  };
# The join is the package; engines and runner ride along as attributes so tests can assert on
# their phase text without re-deriving the wiring.
in
  (pkgs.symlinkJoin {
    name = "strata";
    paths = [engines runner];
    meta = {
      description = "Strata inference engines (generic + EXL3 flash + Qwen4-35B-A3B) for RDNA4, from the strata-exl3-rdna4-patches flake";
      homepage = "https://github.com/WombatFromHell/strata-exl3-rdna4-patches";
      mainProgram = "strata";
      license = lib.licenses.mit;
      sourceProvenance = [lib.sourceTypes.fromSource];
      platforms = lib.platforms.linux;
    };
  })
  // {
    inherit engines runner;
  }