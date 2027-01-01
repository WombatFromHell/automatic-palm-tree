# Build-tier runtime check for hm-llamaswap's handoff/unload helpers. The
# eval suite (tests/llamaswap.nix) only asserts their text; this builds the
# shipped wrappers and executes them against a stub systemctl, proving the
# stop/kill/restore window, the stubborn-unit refusal, and the pre-trap
# list-units failure.
#
# writeShellApplication puts the runtime inputs first on PATH, ahead of the
# inherited PATH, so a $PWD/bin stub cannot win as-is. The harness therefore
# copies each shipped script and rewrites only its `export PATH=` line to put
# $PWD/bin first; the diff assertion below proves the body is byte-identical
# apart from that line, so the flow under test is home.nix's, unmodified.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  cfg = s.hmCfg (s.fixtureHost false ["hm-llamaswap"] {});
  handoff = s.pkgOf "llama-handoff" cfg;
  unload = s.pkgOf "llama-swap-unload" cfg;
in
  pkgs.runCommand "llamaswap-runtime-check" {
    nativeBuildInputs = [
      handoff
      unload
      pkgs.diffutils
      pkgs.gnused
      pkgs.coreutils
    ];
  } ''
    set -eu
    mkdir -p "$out" bin state logs

    cat >bin/systemctl <<'EOF'
    #!/bin/sh
    printf '%s\n' "systemctl $*" >>"$STUB_LOG"
    case "$2" in
      list-units)
        [ -z "''${STUB_LIST_UNITS_FAIL:-}" ] || exit 1
        cat "$STUB_UNITS"
        ;;
      stop)
        if [ -n "''${STUB_STUBBORN_UNIT:-}" ] && [ "$3" = "$STUB_STUBBORN_UNIT" ]; then
          exit 1
        fi
        ;;
    esac
    exit 0
    EOF
    cat >bin/marker-cmd <<'EOF'
    #!/bin/sh
    printf 'ran\n' >"$MARKER_FILE"
    EOF
    chmod +x bin/systemctl bin/marker-cmd

    relocate() {
      cp "$1" "$2"
      sed -i 's|^export PATH=.*$|export PATH="$PWD/bin:$PATH"|' "$2"
      chmod +x "$2"
      grep -q '^export PATH="\$PWD/bin:\$PATH"$' "$2" || {
        echo "relocate: PATH line not rewritten in $2" >&2
        exit 1
      }
      diff <(grep -v '^export PATH=' "$1") <(grep -v '^export PATH=' "$2") || {
        echo "relocate: body differs from the shipped script $1" >&2
        exit 1
      }
    }
    relocate ${handoff}/bin/llama-handoff bin/llama-handoff-under-test
    relocate ${unload}/bin/llama-swap-unload bin/llama-swap-unload-under-test

    cat >state/units.txt <<'EOF'
    valinor-server@demo.service loaded active running demo
    pyroclast-server@pair.service loaded active running pair
    inactive-server@old.service loaded inactive dead old
    llama-swap.service loaded active running router
    EOF

    export STUB_LOG="$PWD/state/stub.log"
    export STUB_UNITS="$PWD/state/units.txt"
    export MARKER_FILE="$PWD/state/cmd-ran"
    export STUB_STUBBORN_UNIT=""
    export STUB_LIST_UNITS_FAIL=""

    cat >expected-stops <<'EOF'
    systemctl --user list-units --type=service --no-legend
    systemctl --user stop valinor-server@demo.service
    systemctl --user stop pyroclast-server@pair.service
    systemctl --user stop llama-swap.service
    systemctl --user unmask valinor-server@demo.service
    systemctl --user unmask pyroclast-server@pair.service
    systemctl --user restart llama-swap.service
    EOF

    # Happy path: active units stop in list order (the inactive one is
    # filtered out by awk), the command runs, restore unmasks and restarts.
    : >"$STUB_LOG"; rm -f "$MARKER_FILE"
    if PATH="$PWD/bin:$PATH" bin/llama-handoff-under-test marker-cmd >logs/happy.out 2>&1; then
      code=0
    else
      code=$?
    fi
    [ "$code" -eq 0 ] || { echo "happy handoff exited $code:"; cat logs/happy.out; exit 1; }
    grep -Fx ran "$MARKER_FILE" || { echo "happy: command did not run"; exit 1; }
    diff -u expected-stops "$STUB_LOG"

    # Stubborn unit: first stop fails, SIGKILL, second stop fails, so the
    # command is refused but restore still unmasks and restarts.
    export STUB_STUBBORN_UNIT="valinor-server@demo.service"
    : >"$STUB_LOG"; rm -f "$MARKER_FILE"
    if PATH="$PWD/bin:$PATH" bin/llama-handoff-under-test marker-cmd >logs/stubborn.out 2>&1; then
      code=0
    else
      code=$?
    fi
    [ "$code" -eq 1 ] || { echo "stubborn handoff exited $code, want 1"; exit 1; }
    [ ! -e "$MARKER_FILE" ] || { echo "stubborn: command ran against a held unit"; exit 1; }
    cat >expected-stubborn <<'EOF'
    systemctl --user list-units --type=service --no-legend
    systemctl --user stop valinor-server@demo.service
    systemctl --user kill --signal=SIGKILL --kill-who=all valinor-server@demo.service
    systemctl --user stop valinor-server@demo.service
    systemctl --user stop pyroclast-server@pair.service
    systemctl --user stop llama-swap.service
    systemctl --user unmask valinor-server@demo.service
    systemctl --user unmask pyroclast-server@pair.service
    systemctl --user restart llama-swap.service
    EOF
    diff -u expected-stubborn "$STUB_LOG"
    export STUB_STUBBORN_UNIT=""

    # Unload: same stop/restore window, no command.
    : >"$STUB_LOG"
    if PATH="$PWD/bin:$PATH" bin/llama-swap-unload-under-test >logs/unload.out 2>&1; then
      code=0
    else
      code=$?
    fi
    [ "$code" -eq 0 ] || { echo "unload exited $code:"; cat logs/unload.out; exit 1; }
    diff -u expected-stops "$STUB_LOG"

    # list-units failure: exits 1 before the restore trap is installed, so
    # no stop, unmask or restart is attempted.
    export STUB_LIST_UNITS_FAIL=1
    : >"$STUB_LOG"; rm -f "$MARKER_FILE"
    if PATH="$PWD/bin:$PATH" bin/llama-handoff-under-test marker-cmd >logs/listfail.out 2>&1; then
      code=0
    else
      code=$?
    fi
    [ "$code" -eq 1 ] || { echo "list-units failure exited $code, want 1"; exit 1; }
    [ ! -e "$MARKER_FILE" ] || { echo "list-units failure: command ran"; exit 1; }
    printf '%s\n' 'systemctl --user list-units --type=service --no-legend' >expected-listfail
    diff -u expected-listfail "$STUB_LOG"

    mkdir -p "$out"
    cp -r state logs "$out/"
  ''
