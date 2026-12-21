#!/usr/bin/env bash
# Shared harness for the PATH-stub suites in tests/. Load with `load helpers` at the top of a
# .bats file: the scratch dir every suite retyped (stubs, an empty call log, the host PATH the
# real-binary tests fall back to) and teardown. `bats_require_minimum_version` lives here, which is
# what makes `run !` legal in bootstrap.bats and njust.bats without BW02.
# Sourced, not run, so it is never globbed as a suite: the extension is .bash.
bats_require_minimum_version 1.5.0

# Suites that need no fixture beyond this use setup/teardown as-is; the rest override setup and
# call harness_stub_dir first, since bats takes the last definition it saw.
setup() { harness_stub_dir; }
teardown() { harness_teardown; }

harness_stub_dir() {
  repo="$PWD"
  host_path="$PATH"
  stubs="$(mktemp -d)"
  calls="$stubs/calls"
  : >"$calls"
  # The elevation prefix njust builds puts $HOME/.nix-profile/bin ahead of PATH, so the stub dir has
  # to be reachable there too; otherwise a --sudo test runs the host's real nix (a real store gc).
  mkdir -p "$stubs/.nix-profile"
  ln -s "$stubs" "$stubs/.nix-profile/bin"
}

harness_teardown() { rm -rf "$stubs"; }

# Assertions on the stub call log (argv as the stub recorded it) and on bats' $output. The log
# ones stay grep — the patterns there are anchored regexes matched against one line per
# invocation — and assert_no_call counts rather than negating grep, so a missing log file fails
# instead of passing on grep's exit 2.
assert_call() { grep -q -- "$1" "$calls"; }
assert_no_call() { [ "$(grep -c -- "$1" "$calls")" = 0 ]; }
assert_calls() { [ "$(grep -c -- "$1" "$calls")" = "$2" ]; }

# $output is one string bats already holds, so absence/presence is a [[ ]] match, not a grep pipe.
assert_out() { [[ $output == *"$1"* ]]; }
assert_no_out() { [[ $output != *"$1"* ]]; }
assert_out_count() { [ "$(grep -c -- "$1" <<<"$output")" = "$2" ]; }

# Status of a sub-runner bats ran with `run`. bats keeps the runner's output in $output and never
# prints it unless the test does, so a failing VM tier would show only bats' assertion line while the
# reason sits in a log nobody named. Dumping it on a bad exit puts it on the tty and, through the
# gate's tee, in the gate's log.
assert_status() {
  [ "$status" = "$1" ] || printf '%s\n' "$output"
  [ "$status" = "$1" ]
}

# stub <name> — write an executable stub from stdin. A quoted heredoc keeps the body unevaluated.
stub() {
  cat >"$stubs/$1"
  chmod +x "$stubs/$1"
}

# Throwaway signing keys for the suites that prove a refusal: gen_key <homedir> <name> prints the
# fingerprint (~0.3s per key, so suites make them in setup_file), sign <homedir> <file> <asc> writes
# a detached signature over it.
gen_key() {
  mkdir -p "$1"
  chmod 700 "$1"
  GNUPGHOME="$1" gpg --batch --no-tty --quiet --pinentry-mode loopback --passphrase '' --gen-key <<EOF 2>/dev/null
Key-Type: RSA
Key-Length: 2048
Key-Usage: sign
Name-Real: $2
Name-Email: fixture@bats.invalid
EOF
  GNUPGHOME="$1" gpg --list-keys --with-colons |
    awk -F: '/^pub:/ {p = 1; next} /^sub:/ {p = 0; next} /^fpr:/ && p {print $10}' | head -n1
}

sign() {
  GNUPGHOME="$1" gpg --batch --no-tty --quiet --pinentry-mode loopback --passphrase '' \
    --armor --detach-sign --output "$3" "$2" 2>/dev/null
}
