# vendor -> the discovery pins that vendor's row sets. The contract lives in lib/graphics.nix;
# this file is only the table, so it takes the packages a row names as arguments and imports
# neither lib nor pkgs. That is what lets lib/host-options.nix call it with no arguments to derive
# the `gpuVendor` enum (attrNames of a record forces the keys, not the values), while
# lib/graphics.nix calls it with the caller's set, so a pin cannot name a mesa the wrapped package
# was not built against.
#
# Values are absolute store paths, colon-separated lists of them, or constants the loader
# interprets. The arguments default to null so a caller that only reads the *names* (the enum in
# lib/host-options.nix) can pass {} -- Nix checks a named pattern at application time, and forcing
# a value is what would need a package set.
# These are discovery *redirects*, never search-path extensions: nothing here names
# LD_LIBRARY_PATH, the one variable that would let a child process find a nixpkgs library.
#
# shortcut: no nvidia row. Off NixOS the proprietary driver's userspace must match the host kernel
# module's version, and GLX has no manifest to pin (libglvnd resolves it through a directory that
# only exists on NixOS), so an env pin cannot serve it -- see .pi/PLAN-gpu-integration.md Gate 0.
# Adding a row here is the only step needed to make a vendor legal for hosts.
{
  mesa ? null,
  intelMediaDriver ? null,
}: let
  # What every mesa-backed vendor shares; a vendor owns only what differs.
  mesaVars = {
    LIBGL_DRIVERS_PATH = "${mesa}/lib/dri";
    GBM_BACKENDS_PATH = "${mesa}/lib/gbm";
    LIBVA_DRIVERS_PATH = "${mesa}/lib/dri";
    __EGL_VENDOR_LIBRARY_FILENAMES = "${mesa}/share/glvnd/egl_vendor.d/50_mesa.json";
  };
in {
  amd =
    mesaVars
    // {
      VK_DRIVER_FILES = "${mesa}/share/vulkan/icd.d/radeon_icd.x86_64.json";
      # The VA driver mesa ships for AMD is radeonsi_drv_video.so; naming it keeps the choice
      # explicit now that a row's VA path can hold more than one vendor's drivers.
      LIBVA_DRIVER_NAME = "radeonsi";
    };

  intel =
    mesaVars
    // {
      # Gen9+ is ANV, Gen7-8 (IVB/HSW/BDW) is HasVK. VK_DRIVER_FILES takes a colon list, so naming
      # one hides the other's hardware instead of failing.
      VK_DRIVER_FILES = "${mesa}/share/vulkan/icd.d/intel_icd.x86_64.json:${mesa}/share/vulkan/icd.d/intel_hasvk_icd.x86_64.json";
      # mesa has never shipped an Intel VA driver -- its lib/dri has no Intel *_drv_video.so -- so
      # iHD comes from intel-media-driver. The path is a colon list (libva scans it) and the name is
      # explicit because two vendors' drivers are now in it.
      LIBVA_DRIVERS_PATH = "${mesa}/lib/dri:${intelMediaDriver}/lib/dri";
      LIBVA_DRIVER_NAME = "iHD";
    };
}
