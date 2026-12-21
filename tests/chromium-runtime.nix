# Eval-tier checks for features/hm-brave/_libs.nix: the runtime library inventory the prebuilt
# Chromium deb resolves into its rpath. Nothing builds -- the module is pure data, so these
# checks prove the partition and the rpath contract without fetching a browser. The build-tier
# proof (the real phases over a synthetic deb) is tests/brave-layout.nix.
let
  core = import ./support.nix;
  inherit (core) lib ck suite pkgs;
  rt = import ../features/hm-brave/_libs.nix;
  # The set the package builds against (support.nix: hm-brave's callPackage target).
  p = pkgs.unstable;
  # attrVals throws by name on a missing attribute, so a typo in the inventory fails this eval
  # with the missing name -- resolution is proved by the suite reaching a verdict at all.
  resolved = lib.attrVals (rt.linked ++ rt.dlopened) p;
in
  suite "chromium-runtime" [
    # The split is a partition: both halves non-empty and nothing in both. The counts live in
    # the ledger, not here -- a dependency add is a deliberate data edit, not test churn.
    (ck "the split is a disjoint, non-empty partition"
      (rt.linked
        != []
        && rt.dlopened != []
        && lib.all (n: !(lib.elem n rt.dlopened)) rt.linked))
    # Every resolved library and the compiler roots a token on the rpath. makeLibraryPath maps
    # each package through getOutput "lib" (multi-output packages root at the .lib output), so
    # the check mirrors that documented mapping: the property proved is that the inventory
    # reaches the rpath without being dropped. The dlopened half is invisible to ldd, so this
    # membership is the eval-tier proof they resolve off NixOS.
    (ck "the rpath carries the compiler and every library"
      (let
        toks =
          lib.strings.splitString ":"
          (lib.makeLibraryPath ([p.stdenv.cc.cc] ++ resolved));
        roots =
          ["${lib.getOutput "lib" p.stdenv.cc.cc}"]
          ++ map (d: "${lib.getOutput "lib" d}") resolved;
      in
        lib.all (r: lib.any (t: lib.hasPrefix r t) toks) roots))
  ]
