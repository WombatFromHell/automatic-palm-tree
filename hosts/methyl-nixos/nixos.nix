{fsLib, ...}: let
  # The layout terraform.sh reproduces from ./terraform.json (ADR-b77ec913151f): it writes the gpt
  # table, formats the labelled partitions and creates the subvolume tree, so the labels it mkfs
  # writes are the device names these mounts name and the options it mounts with are ours
  # (ADR-62773e12d275). Reading the recipe at eval is what keeps a mount from naming a device the
  # run will not create.
  mounts = fsLib.mountsFromRecipe (builtins.fromJSON (builtins.readFile ./terraform.json));
in {
  imports = [./hardware-configuration.nix];

  # The /run/opengl-driver farm stays on the host's stable pin: DRI drivers are dlopened into
  # this host's stable-set apps (niri, DMS), and mesa's glibc must match the dlopening process's
  # loader (lib/graphics.nix contract). An unstable-built GUI app does not use the farm -- it pins
  # driver discovery itself through lib/graphics.nix.
  hardware.graphics.enable = true;
  services.openssh.enable = true;
  features = {
    qemu = {
      enable = false;
      spiceAgent.enable = true;
    };
    niri.niriSpicy.enable = true;
  };

  # The btrfs subvolume tree is declared in ./terraform.json (ADR-887173ed9424), so the host states a
  # path once: every mount here comes from that recipe, and lib/filesystems.nix refuses a declaration
  # terraform.sh cannot stage.
  fileSystems = mounts;
}
