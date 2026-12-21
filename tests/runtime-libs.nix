# Eval-tier checks for every feature _libs.nix: the runtime library inventory the prebuilt
# binaries resolve into their rpath. Nothing builds -- the modules are pure data, so these
# checks prove the partition and the rpath contract without fetching a browser. The build-tier
# proof (the real phases over a synthetic deb) is tests/brave-layout.nix.
let
  core = import ./support.nix;
  inherit (core) lib ck suite pkgs;
  rt = import ../features/hm-brave/_libs.nix;
  zt = import ../features/hm-zed/_libs.nix;
  # Each inventory resolves through the package set its feature builds against (support.nix:
  # hm-brave builds on pkgs.unstable, hm-zed on the loader's set). attrVals throws by name on
  # a missing attribute, so a typo in any inventory fails this eval with the missing name.
  inventories = [
    {
      p = pkgs.unstable;
      names = rt.linked ++ rt.dlopened;
    }
    {
      p = pkgs;
      names = zt.libs;
    }
  ];
  # The set the brave package builds against (support.nix: hm-brave's callPackage target).
  p = pkgs.unstable;
  resolved = lib.attrVals (rt.linked ++ rt.dlopened) p;
in
  suite "runtime-libs" [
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
    # Every inventory in every feature resolves in its build set: the eval-tier proof that a
    # name that rots in any _libs.nix fails here rather than at the next deploy.
    (ck "every _libs inventory resolves in its build set"
      (lib.all (i: lib.all (d: lib.isDerivation d) (lib.attrVals i.names i.p)) inventories))
    # The tie between the two modules: the mesa lib/graphics.nix pins is the mesa this package's
    # rpath carries, so the drivers it names resolve against the libraries the browser dlopens.
    # Both read pkgs.unstable.mesa, and neither may name another.
    (ck "the graphics pins name the mesa this package's rpath carries"
      (let
        mesaLib = "${lib.getOutput "lib" p.mesa}";
        toks = lib.strings.splitString ":" (lib.makeLibraryPath ([p.stdenv.cc.cc] ++ resolved));
        g = core.graphics "amd";
        pins = [
          g.env.LIBGL_DRIVERS_PATH
          g.env.GBM_BACKENDS_PATH
          g.env.__EGL_VENDOR_LIBRARY_FILENAMES
        ];
      in
        lib.all (v: lib.hasPrefix mesaLib v) pins && lib.any (t: lib.hasPrefix mesaLib t) toks))
  ]
