# A host-local function module that pins the kernel using pkgs: exactly what
# lib/builders.nix must catch alongside a kernel feature. The writer calls
# function modules with pkgs, so this resolves; the throw names the module
# without coercing the function to a string.
{ pkgs, ... }:
{
  boot.kernelPackages = pkgs.linux;
}