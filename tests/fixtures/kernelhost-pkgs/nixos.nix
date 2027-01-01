# A host-local function module that pins the kernel using pkgs: exactly what
# lib/builders.nix must catch alongside a kernel feature. The writer calls
# function modules with pkgs, so this resolves; the throw names the module
# without coercing the function to a string. The other destructured args
# assert that the writer passes every specialArg, not a hand-picked subset.
{
  config,
  inferenceRouter,
  optLib,
  ccacheLib,
  pkgs,
  ...
}:
assert config == {};
assert inferenceRouter ? mkKeeper;
assert optLib ? strOpt;
assert ccacheLib ? env; {
  boot.kernelPackages = pkgs.linux;
}
