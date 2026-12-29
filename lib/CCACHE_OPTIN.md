# Opting a feature into ccache

`lib/ccache.nix` is the shared helper for features that compile a large C/C++ or HIP tree.
It gives you the cache environment, a bucket guard, and cmake launcher flags. It does not
wrap your build: the package still opts in explicitly.

## 1. Create the bucket on the host

The parent `/nix/var/cache/ccache` is root-owned, so a sandbox builder cannot create buckets.
Create the feature's bucket once as root (the name normally follows `pname`):

```sh
sudo install -d -m 02775 -g nixbld /nix/var/cache/ccache/my-engine
```

The Nix daemon must also expose `/nix/var/cache/ccache` to sandboxed builds through its
`extra-sandbox-paths` setting (shown as `sandbox-paths` in `nix show-config`).

If the bucket is missing or unusable, the guard prints a warning and points `CCACHE_DIR` at a
private directory inside the build tree. The build still succeeds, but every cache entry is
discarded when the build ends.

## 2. Pass `ccacheLib` from the module to the package

`ccacheLib` is already injected into every host module by `lib/builders.nix`. Accept it in your
module and pass it to `callPackage`:

```nix
{pkgs, ccacheLib, ...}: {
  engine = pkgs.callPackage ./_package.nix {inherit ccacheLib;};
}
```

## 3. Wire the package

```nix
{
  pkgs,
  ccacheLib,
  ...
}:
pkgs.stdenv.mkDerivation {
  pname = "my-engine";

  env = ccacheLib.env "my-engine";
  nativeBuildInputs = [pkgs.ccache];

  preBuild = ''${ccacheLib.cacheDir "my-engine"}'';
  postBuild = ''ccache -s | tail -n 6 || true'';
}
```

For a HIP package, merge the shared ROCm environment too:

```nix
env = therockLib.hipEnv // ccacheLib.env "my-engine";
```

Add the compiler launcher where your build invokes the compiler:

- Direct `cmake` invocation in a phase: append `${ccacheLib.hipLaunchers}`.
- `cmakeFlags` list (C/C++ projects): append `ccacheLib.cmakeFeatures`.
- CMake HIP projects using `cmakeFlags`: add `"-DCMAKE_HIP_COMPILER_LAUNCHER=ccache"` yourself,
  because `cmakeFeatures` has no HIP entry.
- Custom build scripts (for example Cargo `build.rs`): `ccacheLib` only provides the env and
  guard. You must arrange for the script to invoke `ccache` yourself.

## 4. Check it works

Build once to populate the bucket, then rebuild with the same source and look at the
`postBuild` stats for `Hits:`. A rebuild that still reports misses usually means the compiler
command line contains changing absolute paths, or the launcher flag is not reaching the
compiler that produces the cached objects.
