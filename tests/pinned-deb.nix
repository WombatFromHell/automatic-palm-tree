# Build-tier guard for modules/packages/pinned-deb.nix. The eval gate cannot see what a
# derivation puts in $out, so this builds the helper over a stub .deb and asserts the store
# layout. The build's own exit status is the assertion: the helper's installCheckPhase runs
# inside it. Nothing is fetched -- the "asset" is a real dpkg-deb build of a stub tree this
# file writes, so a deb that does not unpack, or an ELF the rewrite cannot run, fails here.
#
# The stub binary is a compiled C program, not a shell script: patchelf needs real ELF bytes,
# and executing it after the rewrite is the proof the interpreter and rpath resolve.
let
  s = import ./support.nix;
  inherit (s) pkgs lib;

  # The record .tack hands back for a fixed release asset (`_meta`). The helper reads exactly
  # two fields of it -- version names the store path, tag names the release page -- so this is
  # the whole contract, and the fixture needs no package-set overlay.
  pin = {
    version = "1.2.3";
    tag = "v1.2.3";
  };

  # The prebuilt-elf contract computed the way the helper computes it: the rewrite must set
  # exactly this rpath (makeLibraryPath takes the compiler's lib output, not the whole
  # derivation — asserting the derivation's own /lib would assert nothing real).
  elf = import ../lib/prebuilt-elf.nix {inherit lib;};
  builtElf = elf {
    inherit (pkgs) stdenv;
    buildInputs = [];
  };
  stub =
    pkgs.runCommand "tool_1.2.3-1_amd64.deb"
    {
      nativeBuildInputs = [
        pkgs.stdenv.cc
        pkgs.dpkg
      ];
    }
    ''
      cat > tool.c <<'EOF'
      #include <stdio.h>
      #include <string.h>
      int main(int argc, char **argv) {
        if (argc > 1 && !strcmp(argv[1], "--version")) { puts("tool 1.2.3"); return 0; }
        if (argc > 1 && !strcmp(argv[1], "--health")) { puts("Tree-sitter\nparser loaded\nHighlight queries found"); return 0; }
        fprintf(stderr, "stub asset: not a real binary\n");
        return 1;
      }
      EOF
      $CC -O0 -o tool tool.c
      mkdir -p pkg/DEBIAN pkg/usr/lib/tool/runtime/grammars pkg/usr/lib/tool/runtime/queries/rust
      printf 'Package: tool\nVersion: 1.2.3-1\nArchitecture: amd64\nMaintainer: fixture <fixture@example.test>\nDescription: fixture .deb for the pinned-deb guard\n' > pkg/DEBIAN/control
      cp tool pkg/usr/lib/tool/tool
      # A real C++ shared library, not a text stub: it NEEDs libstdc++.so.6, so the helper's
      # runtime rpath patch has something real to prove, and the layout asserts the rpath landed.
      $CC -x c++ -shared -fPIC -o pkg/usr/lib/tool/runtime/grammars/rust.so - <<'EOF'
      extern "C" int tree_sitter_rust(void) { return 0; }
      EOF
      printf '(source)\n' > pkg/usr/lib/tool/runtime/queries/rust/highlights.scm
      ${pkgs.dpkg}/bin/dpkg-deb --build pkg $out
    '';

  helper = ../modules/packages/pinned-deb.nix;

  debPkg = pkgs.callPackage helper {
    inherit pin;
    src = stub;
    pname = "tool";
    # Paths inside the deb's tree, relative to the unpack root.
    binary = "usr/lib/tool/tool";
    names = [
      "tool"
      "tool-alias"
    ];
    mainProgram = "tool";
    runtime = "usr/lib/tool/runtime";
    # Shell text expanded at build time, so $out names this package's own store path.
    env = {
      TOOL_RUNTIME = "$out/lib/tool/runtime";
    };
    extraCheck = ''export HOME="$TMPDIR"'';
    description = "fixture: a pinned .deb asset";
    homepage = "https://example.test/tool";
    license = lib.licenses.mit;
  };

  # The check text the helper ships is routed through pkgs.writeShellScript: the phase text
  # contains double quotes, which interpolating inside a quoted string would break, and the
  # wrapper shellchecks it on the way - the eval gate cannot lint a module's shell.
  checkScript = pkgs.writeShellScript "pin-deb-check" debPkg.drvAttrs.installCheckPhase;
in
  pkgs.runCommand "pinned-deb-layout" {
    dependsOn = [debPkg];
    nativeBuildInputs = [pkgs.patchelf];
  } ''
    set -e

    # Every declared name is a wrapper around the rewritten real binary, carrying the env the
    # caller declared.
    test -x "${debPkg}/bin/tool"
    test -x "${debPkg}/bin/tool-alias"
    for name in tool tool-alias; do
      grep -q "TOOL_RUNTIME" "${debPkg}/bin/$name"
      grep -q "lib/tool/tool" "${debPkg}/bin/$name"
    done

    # The real binary sits at $out/lib/<pname>/ with the runtime payload beside it.
    test -x "${debPkg}/lib/tool/tool"
    test ! -e "${debPkg}/tool"
    test -e "${debPkg}/lib/tool/runtime/grammars/rust.so"
    # The grammar is a real C++ library that NEEDs libstdc++, and the helper gave it the
    # binary's rpath — the exact value the prebuilt-elf contract computes for this build.
    test "$(patchelf --print-rpath "${debPkg}/lib/tool/runtime/grammars/rust.so")" = "${builtElf.rpath}"
    test -e "${debPkg}/lib/tool/runtime/queries/rust/highlights.scm"

    # The ELF is rewritten: the interpreter is the pinned cc's dynamic linker, not the host's
    # /lib64 path the deb ships, and the rpath is exactly the prebuilt-elf contract. Running
    # the binary is the observable proof both resolve.
    interp="$(cat ${pkgs.stdenv.cc}/nix-support/dynamic-linker)"
    test "$(patchelf --print-interpreter "${debPkg}/lib/tool/tool")" = "$interp"
    test "$(patchelf --print-rpath "${debPkg}/lib/tool/tool")" = "${builtElf.rpath}"
    "${debPkg}/lib/tool/tool" --version | grep -q "tool 1.2.3"
    "${debPkg}/lib/tool/tool" --health | grep -q "parser loaded"

    # Version, changelog and platform come from the pin record and the asset's architecture,
    # and the derivation installs a check.
    test "${debPkg.name}" = "tool-1.2.3"
    test "${debPkg.meta.changelog}" = "https://example.test/tool/releases/tag/v1.2.3"
    test "${lib.concatStringsSep "," debPkg.meta.platforms}" = "x86_64-linux"
    test "${lib.boolToString debPkg.drvAttrs.doInstallCheck}" = true

    # The shipped check passes on the stamp the pin names, and fails on one it does not, so the
    # check is a guard, not decoration.
    runHook(){ :; }
    export -f runHook
    out="${debPkg}" bash -e ${checkScript} 1.2.3
    wrong="$TMPDIR/wrong-stamp"
    mkdir -p "$wrong/bin"
    printf '#!/bin/sh\necho "tool 9.9.9"\n' > "$wrong/bin/tool"
    chmod +x "$wrong/bin/tool"
    if out="$wrong" bash -e ${checkScript} 1.2.3; then
      echo "installCheckPhase passed on a stamp the pin does not name" >&2
      exit 1
    fi

    mkdir -p $out
  ''
