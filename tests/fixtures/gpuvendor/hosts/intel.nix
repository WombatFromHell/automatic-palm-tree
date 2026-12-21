# Fixture: a host whose GPU is not AMD. lib/graphics.nix keys its discovery pins by this fact, so
# the value has to survive the schema -- an unsupported vendor is the schema's job to refuse.
{hostLib, ...}: {
  system = "x86_64-linux";
  gpuVendor = "intel";
}
