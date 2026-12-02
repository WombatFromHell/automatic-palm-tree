{
  fsLib,
  lib,
  ...
}: let
  # The layout terraform.sh reproduces from ./terraform.json (ADR-b77ec913151f): it writes the gpt
  # table, formats the labelled partitions and creates the subvolume tree, so the labels it mkfs
  # writes are the device names these mounts name and the options it mounts with are ours
  # (ADR-62773e12d275). Reading the recipe at eval is what keeps a mount from naming a device the
  # run will not create.
  mounts = fsLib.mountsFromRecipe (builtins.fromJSON (builtins.readFile ./terraform.json));
in {
  imports = [./hardware-configuration.nix];

  # Deliberately minimal: this host is deployed by the VM tier to prove install -> reboot, so it
  # carries no GL stack, no audio/print/plymouth, and no firmware package set. Those were most of
  # the 6.5 GiB closure, and the closure's bytes are what the push run's register and deploy halves
  # copy - shrinking them is the cheapest speed the tier has.
  # The drive tier logs in over the serial console after the reboot, so root has to hold a password
  # in the installed generation itself: install.sh runs `nixos-install --no-root-passwd`, and its
  # postdeploy chpasswd step only writes the fixture value when the deploy guest reaches it. This is
  # the same value as the `root:` line in tests/vm-spike-secrets.env, which vm-shell.sh types at the
  # prompt, so the login stands whether or not postdeploy ran.
  users.users.root.password = "toortest";

  services.openssh.enable = true;

  # The btrfs subvolume tree is declared in ./terraform.json (ADR-887173ed9424), so the host states a
  # path once: every mount here comes from that recipe, and lib/filesystems.nix refuses a declaration
  # terraform.sh cannot stage.
  fileSystems = mounts;

  # Payload trims, host-local so the real hosts keep NixOS's defaults. Each one drops store paths
  # rather than rebuilding anything: the pinned nixpkgs sources, documentation, and the
  # NetworkManager stack (ADR-d318dc46b944 binds the closure as this tier's cost).
  # Both pins go together - setNixPath is implemented through the registry, so turning only the
  # registry off trips nixpkgs' own assertion (modules/misc/nixpkgs-flake.nix).
  nixpkgs.flake.setFlakeRegistry = false;
  nixpkgs.flake.setNixPath = false;
  documentation.enable = false;

  # Nothing in the tier needs DHCP: tests/vm-check.bats asserts sshd listening and the closure
  # arrives over the host's unix socket. networkd keeps networking managed instead of leaving
  # dhcpcd, wpa_supplicant and the modem stack behind NetworkManager.
  networking.networkmanager.enable = lib.mkForce false;
  networking.useNetworkd = true;
}
