{
  pkgs,
  tackPins,
  pinnedAssetPlatform,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a release .deb, so the version is
  # the tag `tack update mitos` discovered and sha256 is the hash of the .deb it fetched.
  pin = tackPins._meta.mitos;
in
  # Upstream ships a dynamic ELF plus a runtime tree, so nothing here compiles: no rustPlatform,
  # no crate set, no cargoHash to keep in step with the pin. The .deb holds the real binary
  # (usr/lib/mitos/ms) and the runtime tree (307 grammar .so's, queries, themes, tutor,
  # dictionaries); the default languages.toml is compiled into the binary, so the runtime tree is
  # complete as shipped. The binary needs an interpreter+rpath rewrite (lib/prebuilt-elf.nix);
  # its NEEDED set (libgcc_s, libm, libc) is covered by the compiler's lib output the rewrite
  # puts on the rpath, so no buildInputs. `ms` is the only real binary — `mitos` and `hx` are
  # aliases we add, each a wrapper carrying MITOS_RUNTIME the way the deb's own launcher does.
  # The copy, the rewrite, the wrappers and the pin-derived meta are
  # modules/packages/pinned-deb.nix. `ms` reads $HOME even for --health, and the build sandbox
  # has no writable one; --health rust is upstream's own release gate (test-release.py), so the
  # build proves the grammars dlopen and the queries load from the runtime we install.
  pkgs.callPackage ../../modules/packages/pinned-deb.nix {
    inherit pin;
    src = tackPins.mitos;
    pname = "mitos";
    # Paths inside the deb's tree, relative to the unpack root.
    binary = "usr/lib/mitos/ms";
    runtime = "usr/lib/mitos/runtime";
    names = [
      "ms"
      "mitos"
      "hx"
    ];
    mainProgram = "ms";
    # Shell text expanded at build time: every wrapper points at the runtime the deb carries,
    # the same contract the deb's /usr/bin/ms launcher keeps.
    env = {
      MITOS_RUNTIME = "$out/lib/mitos/runtime";
    };
    description = "Mitos — a modern, batteries-included, modal text editor in Rust (a Helix fork)";
    homepage = "https://github.com/mitos-editor/mitos";
    license = pkgs.lib.licenses.mpl20;
    systems = [pinnedAssetPlatform];
    # The licence ships beside the binary, in the layout Home Manager and nixpkgs read.
    extraInstall = ''
      mkdir -p $out/share/licenses/mitos
      cp usr/share/doc/mitos/LICENSE $out/share/licenses/mitos/LICENSE
    '';
    # The build sandbox has no writable HOME. --health rust is upstream's own release gate: it
    # proves the grammars dlopen and the highlight queries load from the runtime we install.
    extraCheck = ''
      export HOME="$TMPDIR"
      # --health exits 0 even when a parser is unavailable, so the proof is the text: the
      # parser line must say loaded, not merely contain the word parser.
      "$out/bin/ms" --health rust | grep -q "parser.*loaded"
      # yaml.so NEEDs libstdc++: without the runtime rpath it cannot dlopen and the parser
      # is unavailable — the regression this check exists for.
      "$out/bin/ms" --health yaml | grep -q "parser.*loaded"
    '';
  }
