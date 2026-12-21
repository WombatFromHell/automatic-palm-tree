# The patchelf contract for prebuilt ELF binaries (features/hm-brave, features/hm-zed): one
# rpath -- the compiler plus every build input -- and one interpreter, defined once so the
# two consumers cannot drift. Both interpolate the strings into their installPhase shell.
{lib}: {
  stdenv,
  buildInputs,
}: {
  rpath = lib.makeLibraryPath ([stdenv.cc.cc] ++ buildInputs);
  # A shell snippet, not a store path: read at build time from the pinned cc, so the
  # interpreter follows whatever compiler the consumer builds with.
  linker = "$(cat \"\$NIX_CC/nix-support/dynamic-linker\")";
}
