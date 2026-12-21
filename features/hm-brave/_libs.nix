# The runtime library inventory for the prebuilt Chromium deb (features/hm-brave). One data
# definition, two consumers: the package resolves every name through its own package set (a
# callPackage default) into buildInputs, and the rpath is built from the same list -- the two
# cannot diverge. A name that does not exist in the set fails the eval with that name.
#
# The split is the reason the rpath carries libraries ldd cannot see:
# - linked: DT_NEEDED of the binaries; the loader resolves them from the rpath directly.
# - dlopened: resolved at runtime with dlopen(), invisible to ldd. The GL/VA stack (mesa,
#   libglvnd, libva, libvdpau, vulkan-loader) plus the desktop services (pipewire -- Wayland
#   screen capture dlopens libpipewire-0.3.so.0 -- libpulseaudio, libnotify, libsecret).
#   nixpkgs' glibc loader never reads the host's ld.so.cache, so on non-NixOS hosts the host's
#   own GL libs are unreachable anyway -- and useless even if exposed, because DT_RUNPATH is
#   not transitive: the host libs' own deps resolve against their empty RUNPATH and die.
#   nixpkgs' mesa/glvnd/va dirs are self-consistent (their RUNPATHs carry libdrm etc.) and
#   contain no general-purpose libs, so nothing else gets shadowed. NixOS still prefers
#   /run/opengl-driver/lib via the wrapper's LD_LIBRARY_PATH.
{
  linked = [
    "alsa-lib"
    "at-spi2-atk"
    "at-spi2-core"
    "atk"
    "cairo"
    "cups"
    "dbus"
    "expat"
    "gdk-pixbuf"
    "glib"
    "gtk3"
    "libdrm"
    "libgbm"
    "libx11"
    "libxcb"
    "libxcomposite"
    "libxcursor"
    "libxdamage"
    "libxext"
    "libxfixes"
    "libxi"
    "libxkbcommon"
    "libxrandr"
    "libxrender"
    "libxscrnsaver"
    "libxtst"
    "nspr"
    "nss"
    "pango"
    "systemd"
    "wayland"
  ];
  dlopened = [
    "libglvnd"
    "libnotify"
    "libpulseaudio"
    "libsecret"
    "libva"
    "libvdpau"
    "mesa"
    "pipewire"
    "vulkan-loader"
  ];
}
