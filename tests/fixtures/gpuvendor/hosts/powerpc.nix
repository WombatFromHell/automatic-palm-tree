# Fixture: a GPU vendor the discovery table does not know. lib/graphics.nix keys its pins by this
# fact, so the schema has to refuse it instead of letting it reach a wrapper as a missing attribute.
{hostLib, ...}: {
  system = "x86_64-linux";
  gpuVendor = "powerpc";
}
