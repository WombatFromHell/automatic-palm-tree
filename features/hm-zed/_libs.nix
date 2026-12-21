# Runtime library inventory for the prebuilt zed binary (features/hm-zed), same pattern as
# features/hm-brave/_libs.nix: _package.nix resolves every name through its own package set
# (a callPackage default) into buildInputs, and the rpath (lib/prebuilt-elf.nix) is built from
# the same list -- the two cannot diverge. A name that does not exist in the set fails the
# eval with that name.
{
  libs = [
    "glib"
    "libbsd"
    "libX11"
    "libXau"
    "libxcb"
    "libXdmcp"
    "libxkbcommon"
    "zlib"
    "alsa-lib"
    "wayland"
    "vulkan-loader"
  ];
}
