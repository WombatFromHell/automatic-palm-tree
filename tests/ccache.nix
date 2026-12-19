# Eval-tier checks for lib/ccache.nix: one env block, one warn-only directory guard, and the
# launcher flags each build system takes. Nothing builds -- the guard is shell text, so what is
# asserted here is that it warns about the bucket root must create and falls back to a private dir
# instead of failing the build when the bucket is missing or not writable by the build users.
let
  core = import ./support.nix;
  inherit (core) lib ck suite;
  ccacheLib = import ../lib/ccache.nix {inherit lib;};
  guard = ccacheLib.cacheDir "strata";
in
  suite "ccache" [
    (ck "bucket path follows the name" ((ccacheLib.env "strata").CCACHE_DIR == "/nix/var/cache/ccache/strata"))
    (ck "objects stay group-readable" ((ccacheLib.env "strata").CCACHE_UMASK == "007"))
    # stdenv's cc-wrapper forwards -frandom-seed=<output hash>, so without sloppiness every rebuild
    # misses; the cap keeps a shared bucket bounded.
    (ck "rebuilds can hit" ((ccacheLib.env "strata").CCACHE_SLOPPINESS == "random_seed"))
    (ck "bucket is capped" ((ccacheLib.env "strata").CCACHE_MAXSIZE == "4Gi"))
    # Root creates the bucket by hand: the parent is 0755 root:root, so a builder cannot mkdir there.
    (ck "the guard names the recipe" (lib.hasInfix "install -d -m 02775" guard))
    # An unusable bucket degrades to a private dir under the build tree, not to a failed build.
    (ck "an unusable bucket falls back" (lib.hasInfix "export CCACHE_DIR=" guard))
    (ck "the guard tests writability" (lib.hasInfix "! -w \"$CCACHE_DIR\"" guard))
    # `stat -cg` is parsed as format `-c cg`, so the group check must ask for %G by name.
    (ck "the guard compares the group name" (lib.hasInfix "stat -c %G" guard))
    # HIP device code goes through CMAKE_HIP_COMPILER_LAUNCHER; the C++ launcher alone leaves it out.
    (ck "hip launchers cover device code"
      (lib.hasInfix "-DCMAKE_HIP_COMPILER_LAUNCHER=ccache" ccacheLib.hipLaunchers
        && lib.hasInfix "-DCMAKE_CXX_COMPILER_LAUNCHER=ccache" ccacheLib.hipLaunchers))
    # llama-style packages take cmake features instead of a restated cmake argv.
    (ck "cmake launchers cover C and C++" (ccacheLib.cmakeFeatures
      == [
        "-DCMAKE_C_COMPILER_LAUNCHER=ccache"
        "-DCMAKE_CXX_COMPILER_LAUNCHER=ccache"
      ]))
  ]
