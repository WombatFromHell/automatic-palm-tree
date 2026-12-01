# Build-tier guard for modules/packages/pinned-release.nix. The eval gate cannot see what a
# derivation puts in $out, so this builds the helper over a stub release asset and asserts the
# store layout. The build's own exit status is the assertion: the helper's installCheckPhase runs
# inside it. Nothing is fetched -- the "asset" is text this file writes.
#
# All three shapes the shipped callers use are built: a directory asset holding the executable
# beside a LICENSE (features/hm-ank), a pin whose path IS the single-file binary (features/hm-xilo),
# and a release whose stamp is a subcommand rather than a flag (features/hm-pi).
let
  s = import ./support.nix;
  inherit (s) pkgs lib;

  # The record .tack hands back for a fixed release asset (`_meta`). The helper reads exactly two
  # fields of it -- version names the store path, tag names the release page -- so this is the whole
  # contract, and the fixture needs no package-set overlay.
  pin = {
    version = "1.2.3";
    tag = "v1.2.3";
  };

  # A stub "binary". It stamps pin.version, which is what the helper's check greps for; anything
  # else it is asked to do is a visible failure rather than a silent success.
  stamp = pkgs.writeShellScript "tool-linux-amd64" ''
    if [ "$1" = "--version" ]; then echo "tool 1.2.3"; exit 0; fi
    echo "stub asset: not a real binary" >&2
    exit 1
  '';

  dirAsset = pkgs.runCommand "tool-dir-asset" {} ''
    mkdir -p $out
    cp ${stamp} $out/tool
    printf 'MIT\n' > $out/LICENSE
  '';

  helper = ../modules/packages/pinned-release.nix;

  dirPkg = pkgs.callPackage helper {
    inherit pin;
    src = dirAsset;
    pname = "tool-cli";
    binary = "$src/tool";
    mainProgram = "tool";
    # The licence is shipped beside the binary, in the layout Home Manager and nixpkgs read.
    extraInstall = ''
      mkdir -p $out/share/licenses/tool-cli
      cp "$src/LICENSE" $out/share/licenses/tool-cli/LICENSE
    '';
    extraCheck = ''export HOME="$TMPDIR"'';
    description = "fixture: a pinned release asset in a directory";
    homepage = "https://example.test/tool";
    license = lib.licenses.mit;
  };

  filePkg = pkgs.callPackage helper {
    inherit pin;
    src = stamp;
    pname = "tool";
    binary = "$src";
    mainProgram = "tool";
    description = "fixture: a pinned release asset that is the binary itself";
    homepage = "https://example.test/tool";
    license = lib.licenses.mit;
  };

  # A release that stamps on a subcommand: pig prints its version on `pig version`, and `pig
  # --version` prints the Pi version pig follows. This stub answers `version` ONLY, so a helper that
  # hardcoded `--version` fails this build instead of passing it.
  subStamp = pkgs.writeShellScript "tool-sub-linux-amd64" ''
    if [ "$1" = "version" ]; then echo "tool 1.2.3"; exit 0; fi
    echo "stub asset: stamps on the version subcommand only" >&2
    exit 1
  '';

  subPkg = pkgs.callPackage helper {
    inherit pin;
    src = subStamp;
    pname = "tool-sub";
    binary = "$src";
    mainProgram = "tool";
    versionArgs = "version";
    description = "fixture: a pinned release asset whose stamp is a subcommand";
    homepage = "https://example.test/tool-sub";
    license = lib.licenses.mit;
  };
  # The check text the helper ships is routed through pkgs.writeShellScript: the phase text
  # contains double quotes, which interpolating inside a quoted string would break, and the
  # wrapper shellchecks it on the way - the eval gate cannot lint a module's shell.
  checkScript = pkgs.writeShellScript "pin-stamp-check" dirPkg.drvAttrs.installCheckPhase;
in
  pkgs.runCommand "pinned-release-layout" {dependsOn = [dirPkg filePkg subPkg];} ''
    set -e

    # One executable, named for the program the meta promises, in all three shapes.
    test -x "${dirPkg}/bin/tool"
    test -x "${filePkg}/bin/tool"
    test -x "${subPkg}/bin/tool"
    test ! -e "${dirPkg}/tool"
    test -e "${dirPkg}/share/licenses/tool-cli/LICENSE"

    # The release page is the tag the pin resolved, beside the homepage the caller states, so it
    # cannot drift from the asset.
    test "${dirPkg.meta.changelog}" = "https://example.test/tool/releases/tag/v1.2.3"

    # The shipped check passes on the stamp the pin names. The phase text calls runHook, which the
    # builder's phase runner supplies, so the harness stubs it; bash, not sh, so the stub reaches
    # the child, and -e, because without it the trailing postInstallCheck masks a failing grep.
    runHook(){ :; }
    export -f runHook
    out="${dirPkg}" bash -e ${checkScript} 1.2.3

    # A stamp the pin does not name must not pass, so the check is a guard, not decoration.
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
