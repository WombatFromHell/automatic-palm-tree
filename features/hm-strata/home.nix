# 'hm-strata': PolyStrata's AMD inference engine, built from the .tack pin (see ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile -> "hm-strata"), like
# every other feature -- the feature list is the gate, no extra enable flag.
#
# The engine is the whole install: `strata`, its card probe `strata-device`, the picture readers and
# the hipBLASLt tuning tables, all beside one another because PolyStrata resolves its companions by
# path. Nothing is written outside the store, so `tack update strata` is what moves it. PolyStrata's
# Terminal -- the Python app that owns the models, settings and the data folder -- is not shipped
# here; pointing it at this engine is the host's own run config.
#
# The tuning tables stay opt-in: STRATA_HIPBLASLT_TABLE=on (or the run config's hipblaslt_table) is
# what uses them. Upstream leaves them off outside gfx1151 because a table chooses which hipBLASLt
# solution runs the prompt's dense GEMMs, so answers differ in the last digits -- about 1% faster
# prompts and about 2% slower decode on gfx1201.
{
  lib,
  config,
  pkgs,
  ...
}: let
  cfg = config.features.strata;

  # gpuTargets is not a package-set member: it is the card, so the host names it and this module
  # hands it over. callPackage supplies the rest (tackPins, rocmPackages, cmake, ninja).
  engine = pkgs.callPackage ./_package.nix {inherit (cfg) gpuTargets;};
in {
  # The GPU interface of the build in one option: the code objects it compiles and the tuning tables
  # it copies are the same list, so a card is named once, not twice.
  options.features.strata.gpuTargets = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = ["gfx1200" "gfx1201"];
    description = ''
      gfx architectures Strata is compiled for. The RX 9070 names both RDNA4 architectures; an empty
      list is refused, because HIP is the only backend this feature ships.
    '';
  };

  # Declaring an option means the module system wants the config explicit, not bare on the top level.
  # The engine ships no Terminal, so GGUF pulls for --loop-model happen from the shell.
  config.home.packages = [engine pkgs.unstable.huggingface-cli];
}
