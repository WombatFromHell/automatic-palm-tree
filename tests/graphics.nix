# Eval-tier checks for lib/graphics.nix and its table (lib/gpu-vendors.nix): the discovery-pin
# contract, each vendor's row, and the xdg-open scrub. Nothing builds -- the pins are read off the
# exported pin set and the manifests they name are parsed and stat'ed in the pinned set.
#
# Rigour is weighted by what the fleet actually has: AMD is every non-NixOS host today, so its row
# is checked pin by pin (existence, manifest resolution, VA driver); intel is checked for the shape
# that differs (both Vulkan manifests, VA from intel-media-driver); nvidia is checked as absent,
# because an env pin cannot serve it (.pi/PLAN-gpu-integration.md Gate 0). Profile wiring is
# tests/wrap.nix, the shipped wrapper text is tests/brave-layout.nix.
let
  core = import ./support.nix;
  inherit (core) lib ck suite pkgs;

  inherit (pkgs) unstable;
  inherit (unstable) mesa;
  intelMediaDriver = unstable.intel-media-driver;

  graphics = vendor:
    (import ../lib/graphics.nix {inherit lib;}) {
      pkgs = unstable;
      inherit vendor;
    };
  env = vendor: (graphics vendor).env;
  # The table with no packages: lib/host-options.nix derives the gpuVendor enum from exactly this
  # call, so the names checked here are the names a host may declare.
  rows = import ../lib/gpu-vendors.nix {
    inherit mesa intelMediaDriver;
  };
  vendorNames = lib.attrNames (import ../lib/gpu-vendors.nix {});

  # A manifest the loader can follow end to end: absolute library_path, and the library exists.
  # Relative or dangling means the pin names a manifest nothing resolves.
  manifestResolves = path: let
    # builtins.fromJSON refuses a string that names a store path, and the two manifest formats
    # differ in spacing, so match the field out rather than parsing: an absolute store path that
    # exists is exactly what the loader has to be able to follow.
    m = builtins.match ''.*"library_path"[ ]*:[ ]*"(/nix/store/[^"]+)".*'' (builtins.readFile path);
  in
    m != null && builtins.pathExists (builtins.head m);
  # Every store path a colon-list pin names exists.
  pinPathsExist = v: lib.all builtins.pathExists (lib.splitString ":" v);
  # The pins that are paths, as opposed to loader constants like LIBVA_DRIVER_NAME.
  pathPins = e: lib.filter (k: lib.hasPrefix "/nix/store" e.${k}) (lib.attrNames e);
in
  suite "graphics" [
    # ── amd: the fleet's only GPU, so the row is pinned name by name ──────────────────────────
    (ck "the amd row is exactly the pins we claim"
      ((lib.sort (a: b: a < b) (lib.attrNames (env "amd")))
        == lib.sort (a: b: a < b) [
          "LIBGL_DRIVERS_PATH"
          "GBM_BACKENDS_PATH"
          "LIBVA_DRIVERS_PATH"
          "LIBVA_DRIVER_NAME"
          "VK_DRIVER_FILES"
          "__EGL_VENDOR_LIBRARY_FILENAMES"
        ]))

    # The table is only as good as the files it names: a rename in mesa would otherwise ship as a
    # pin at a path nothing owns, which fails as silent software rendering, not as an error.
    (ck "every amd pin names a path that exists in the pinned set"
      (lib.all (k: pinPathsExist (env "amd").${k}) (pathPins (env "amd"))))

    (ck "every manifest amd names resolves to a library that exists"
      (manifestResolves (env "amd").VK_DRIVER_FILES
        && manifestResolves (env "amd").__EGL_VENDOR_LIBRARY_FILENAMES))

    (ck "the VA directory amd names holds the driver amd names"
      (lib.elem "${(env "amd").LIBVA_DRIVER_NAME}_drv_video.so"
        (lib.attrNames (builtins.readDir (env "amd").LIBVA_DRIVERS_PATH))))

    # LD_LIBRARY_PATH is the one variable that extends library search, so it is the one that would
    # let a child process reach a nixpkgs library. No row may name it, and every path a row does
    # name has to be a store path.
    (ck "no row extends the library search path"
      ((lib.all (r: !(lib.hasAttr "LD_LIBRARY_PATH" r)) (lib.attrValues rows))
        && (lib.all
          (k: lib.all (p: lib.hasPrefix "/nix/store" p) (lib.splitString ":" (env "amd").${k}))
          (pathPins (env "amd")))))

    # ── intel: the shape that differs, not a restatement of the shared row ────────────────────
    (ck "intel names both Vulkan manifests its hardware needs (ANV is Gen9+, HasVK Gen7-8)"
      ((env "intel").VK_DRIVER_FILES
        == "${mesa}/share/vulkan/icd.d/intel_icd.x86_64.json:${mesa}/share/vulkan/icd.d/intel_hasvk_icd.x86_64.json"
        && lib.all manifestResolves (lib.splitString ":" (env "intel").VK_DRIVER_FILES)))

    # mesa has never shipped an Intel VA driver, so the pin has to reach intel-media-driver and
    # name iHD explicitly: two vendors' drivers now share the path.
    (ck "intel's VA comes from intel-media-driver and names iHD"
      ((env "intel").LIBVA_DRIVER_NAME
        == "iHD"
        && lib.elem "${intelMediaDriver}/lib/dri" (lib.splitString ":" (env "intel").LIBVA_DRIVERS_PATH)
        && lib.elem "iHD_drv_video.so"
        (lib.attrNames (builtins.readDir "${intelMediaDriver}/lib/dri"))))

    (ck "intel, like amd, substitutes no glvnd vendor"
      ((env "intel").__GLX_VENDOR_LIBRARY_NAME or null == null))

    # ── nvidia: absent by design ──────────────────────────────────────────────────────────────
    (ck "nvidia has no row, and a direct request fails by name"
      (let
        g = graphics "nvidia";
        r = builtins.tryEval g.env;
      in
        !r.success && !(lib.elem "nvidia" vendorNames)))

    # ── the enum, the scrub, and the wrapper form ─────────────────────────────────────────────
    # A host may only declare a vendor the table can pin: the enum is the table's own names.
    (ck "the gpuVendor enum is the table's names"
      (vendorNames == ["amd" "intel"]))

    # A pin the scrub does not unset leaks into xdg-open children through the wrapper's PATH
    # prefix. The scrub is vendor-blind, so it unsets every row's names, not just this host's.
    (ck "the scrub unsets every row's names, not just this host's"
      (let
        g = graphics "amd";
        all = lib.unique (lib.concatMap lib.attrNames (lib.attrValues rows));
      in
        lib.all (v: lib.hasInfix "--unset ${v}" g.scrubbedXdgUtils.drvAttrs.buildCommand) all))

    # --set, not --set-default: a stale pin inherited from an old generation must not outrank the
    # new wrapper's. This list is the whole pin surface now that graphics.wrap is gone.
    (ck "makeWrapperArgs sets every pin and never inherits a stale one"
      (let
        a = (graphics "amd").makeWrapperArgs;
      in
        a
        == lib.flatten (lib.mapAttrsToList (k: v: ["--set" k v]) (env "amd"))
        && !(lib.elem "--set-default" a)
        && lib.length a == 3 * builtins.length (lib.attrNames (env "amd"))))

    # The mesa the pins name is the mesa the caller's set provides, so a pin cannot name a mesa the
    # wrapped package was not built against.
    (ck "every mesa pin comes from the caller's package set"
      (lib.all (k: lib.hasPrefix "${mesa}" (env "amd").${k}) (pathPins (env "amd"))))
  ]
