#!/usr/bin/env bats
# features/hm-brave/check-signature-drift.sh: real gpg, throwaway keypairs, curl stubbed to serve
# fixture bytes. The script's value is what it refuses, so the two refusals that matter -- a payload
# that moved, and a signer outside the pinned fingerprints -- are proven here without network.

load helpers

setup_file() {
  keys_template="$(mktemp -d)"
  export keys_template
  # Two signing keys: the pinned one and a second that is in the keyring but not pinned. The
  # keyring carries both, so only the fingerprint list can tell them apart -- which is the
  # discriminator verify.sh relies on and the one this script must not loosen.
  gen_key "$keys_template/release" "Fixture Checksums Release" >"$keys_template/release.fp"
  gen_key "$keys_template/other" "Fixture Checksums Other" >/dev/null
  for k in release other; do
    GNUPGHOME="$keys_template/$k" gpg --quiet --export --armor >"$keys_template/$k.asc" 2>/dev/null
  done
  cat "$keys_template/release.asc" "$keys_template/other.asc" >"$keys_template/keyring.asc"
}

teardown_file() { rm -rf "$keys_template"; }

sri() { printf 'sha256-%s' "$(openssl dgst -sha256 -binary "$1" | base64 -w0)"; }

setup() {
  harness_stub_dir
  keys="$stubs/keys"
  cp -r "$keys_template" "$keys"
  root="$stubs/repo"
  mkdir -p "$root/.tack" "$root/features/hm-brave" "$stubs/serve"
  cp "$keys/keyring.asc" "$root/features/hm-brave/checksums-key.asc"
  printf '  fingerprints = lib.escapeShellArgs [\n    "%s"\n  ];\n' "$(cat "$keys/release.fp")" \
    >"$root/features/hm-brave/_package.nix"

  printf '%s  brave-browser_1.101.67_amd64.deb\n' "$(head -c 4096 /dev/urandom | sha256sum | cut -d' ' -f1)" \
    >"$stubs/serve/payload"
  sign "$keys/release" "$stubs/serve/payload" "$stubs/serve/asc"
  sign "$keys/other" "$stubs/serve/payload" "$stubs/serve/asc-other"
  printf 'a signature the lock still holds\n' >"$stubs/serve/asc-stale"

  # The lock's signature hash is whatever is NOT served, so a drift run has something to move.
  jq -n --arg ph "$(sri "$stubs/serve/payload")" --arg ah "$(sri "$stubs/serve/asc-stale")" \
    '{ "brave-checksum": {url: "https://fixture.test/payload", sha256: $ph},
       "brave-checksum-asc": {url: "https://fixture.test/asc", sha256: $ah} }' \
    >"$root/.tack/pins.lock.json"

  # Serves $stubs/serve/<basename of url> and logs each fetch, so a refusal can be shown to have
  # happened before any bytes moved.
  # shellcheck disable=SC2016  # the $ below are the stub's own, expanded when it runs, not here.
  printf '#!/usr/bin/env bash\nwhile [ $# -gt 0 ]; do case "$1" in -o) o=$2; shift 2;; \
*) u=$1; shift;; esac; done\necho "$u" >> "%s"\ncp "%s/$(basename "$u")" "$o"\n' \
    "$calls" "$stubs/serve" >"$stubs/curl"
  chmod +x "$stubs/curl"
}

drift() {
  run env PATH="$stubs:$host_path" bash "$repo/features/hm-brave/check-signature-drift.sh" "$root"
}

locked_asc() { jq -r '.["brave-checksum-asc"].sha256' "$root/.tack/pins.lock.json"; }

@test "an in-sync signature is reported and the lock is left alone" {
  jq --arg ah "$(sri "$stubs/serve/asc")" '.["brave-checksum-asc"].sha256 = $ah' \
    "$root/.tack/pins.lock.json" >"$stubs/lock" && mv "$stubs/lock" "$root/.tack/pins.lock.json"
  drift
  assert_status 0
  assert_out "in sync"
  [ "$(locked_asc)" = "$(sri "$stubs/serve/asc")" ]
}

@test "a re-sign by a pinned key relocks the signature and nothing else" {
  before_payload=$(jq -r '.["brave-checksum"].sha256' "$root/.tack/pins.lock.json")
  drift
  assert_status 0
  assert_out "relocked brave-checksum-asc"
  [ "$(locked_asc)" = "$(sri "$stubs/serve/asc")" ]
  [ "$(jq -r '.["brave-checksum"].sha256' "$root/.tack/pins.lock.json")" = "$before_payload" ]
}

@test "a signature from a key that is in the keyring but not pinned refuses" {
  cp "$stubs/serve/asc-other" "$stubs/serve/asc"
  before=$(locked_asc)
  drift
  assert_status 1
  assert_out "not one of the pinned fingerprints"
  [ "$(locked_asc)" = "$before" ]
}

@test "a payload that moved refuses instead of relocking over a new checksum" {
  head -c 4096 /dev/urandom >"$stubs/serve/payload"
  before=$(locked_asc)
  drift
  assert_status 1
  assert_out "the payload itself moved"
  [ "$(locked_asc)" = "$before" ]
}

@test "a package with no pinned fingerprints refuses before fetching" {
  printf '  fingerprints = [];\n' >"$root/features/hm-brave/_package.nix"
  drift
  assert_status 1
  assert_out "no pinned fingerprints"
  assert_no_call "fixture.test"
}
