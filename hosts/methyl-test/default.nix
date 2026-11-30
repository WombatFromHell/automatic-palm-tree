{hostLib, ...}:
hostLib.mergeModules (
  hostLib.profiles ../methyl-base ["core"]
  ++ [
    {
      # The VM tier's host: a minimal bootable environment, not a desktop. The loader, kernel
      # params and NetworkManager come from nixos-defaults; btrfs is the filesystem terraform.sh's
      # layout formats and mounts. Home Manager is off on purpose - the home generation's packages
      # were the largest single slice of the closure, and no part of the tier proves a desktop.
      nixosModules = [../methyl-base/nixos-defaults.nix];
      ownsWholeDisk = true;
      features = ["nixos-btrfs"];
      users.josh.hmEnabled = false;
    }
  ]
)
