# Fixture: a host whose GPU is not AMD. lib/graphics.nix pins one AMD Vulkan ICD, so
# lib/hosts.nix must reject this at evaluation time rather than silently shipping a
# hidden ICD.
{hostLib, ...}: {
  system = "x86_64-linux";
  gpuVendor = "intel";
}
