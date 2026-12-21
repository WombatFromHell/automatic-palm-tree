{hostLib, ...}:
hostLib.mergeModules (
  hostLib.profiles ../methyl-base/profiles ["methyl-kde"]
  # The Intel iGPU row of lib/graphics.nix: the Mac's GPU is not the fleet's AMD default.
  # Not deployable yet (hardware-configuration.nix is still VM-shaped), so the row is
  # unexercised -- shortcut: verify on real hardware when methyl joins the fleet.
  ++ [{features = ["nixos-cachyos"];} {gpuVendor = "intel";}]
)
