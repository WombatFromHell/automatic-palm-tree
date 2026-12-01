{fsLib, ...}: let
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
  services.openssh.enable = true;

  # The btrfs subvolume tree is declared in ./terraform.json (ADR-887173ed9424), so the host states a
  # path once: every mount here comes from that recipe, and lib/filesystems.nix refuses a declaration
  # terraform.sh cannot stage.
  fileSystems = mounts;
}
