# Eval-tier checks for lib/prebuilt-elf.nix: the patchelf contract (one rpath, one interpreter)
# shared by the prebuilt ELF packages. Nothing builds -- the strings are computed over a
# synthetic buildInputs; the real wiring is proved at build tier by tests/brave-layout.nix
# (brave) and consumed identically by hm-zed.
let
  core = import ./support.nix;
  inherit (core) lib ck suite pkgs;
  elf =
    (import ../lib/prebuilt-elf.nix {inherit lib;})
    {
      stdenv = pkgs.unstable.stdenv;
      buildInputs = [pkgs.unstable.zlib];
    };
in
  suite "prebuilt-elf" [
    # The rpath is the compiler plus every build input, each rooting a colon-separated token
    # (makeLibraryPath maps each through getOutput "lib", so the check mirrors that mapping):
    # the shape both consumers interpolate into their installPhase depends on.
    (ck "the rpath carries the compiler and every build input"
      (let
        toks = lib.strings.splitString ":" elf.rpath;
        roots =
          map (d: "${lib.getOutput "lib" d}")
          [pkgs.unstable.stdenv.cc.cc pkgs.unstable.zlib];
      in
        lib.all (r: lib.any (t: lib.hasPrefix r t) toks) roots))
    # The interpreter is a shell snippet reading the pinned cc's dynamic-linker at build time
    # (not a store path baked at eval), so both consumers get one definition of it.
    (ck "the interpreter reads the pinned cc's dynamic-linker"
      (elf.linker == "$(cat \"\$NIX_CC/nix-support/dynamic-linker\")"))
  ]
