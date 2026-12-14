# 'hm-strata's engine package, thin on purpose: the fork flake's own outputs do the work --
# engines.nix compiles the two RDNA4 ELFs (strata, strata-qwen4) from the fork's tracked tree
# against TheRock's ROCm SDK, and cli wraps tools/run_exl3.py and serve/server.py on a nix
# python. This file only joins them into one closure ($out/bin has the engines and strata-cli,
# src/ -> the build tree the run config's relative paths resolve against). strata-server.sh
# passes `serve` itself, so the CLI needs no shim beside it.
{
  lib,
  pkgs,
  stdenv,
  tackPins,
  gpuTargets,
}: let
  # The fork (.tack pin `strata`, frozen at branch amd-exl3-community) is the single source of
  # truth. Its flake is called directly -- builtins.getFlake refuses store paths -- and needs only
  # `self`, which its src filters read from; its own .tack lock supplies nixpkgs, TheRock and llama.cpp.
  input = tackPins.strata;
  outputs = (import "${input}/flake.nix").outputs {self = input;};
  system = stdenv.hostPlatform.system;

  # Their engines.nix, on OUR nixpkgs: gpuTargets is the feature's whole GPU interface and must
  # reach the code objects. An empty list is refused there (HIP is the only backend shipped).
  engines = outputs.lib.mkEngines {inherit pkgs gpuTargets;};
  # The join is the package; engines rides along as an attribute so tests can assert on
  # its phase text without re-deriving the wiring.
in
  (pkgs.symlinkJoin {
    name = "strata";
    paths = [engines outputs.packages.${system}.cli];
    meta = {
      description = "Strata inference engines (EXL3 / Qwen4-35B-A3B)";
      homepage = "https://github.com/WombatFromHell/Strata";
      mainProgram = "strata";
      license = lib.licenses.mit;
      sourceProvenance = [lib.sourceTypes.fromSource];
      platforms = lib.platforms.linux;
    };
  })
  // {
    inherit engines;
  }
