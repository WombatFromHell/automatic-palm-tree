#!/usr/bin/env bats
# features/hm-brave/verify.sh: real gpg, throwaway keypairs, no network and no eval. What the build
# phase must refuse is a signature the vendored keyring does not carry, a signer outside the pinned
# fingerprints, and a checksum that does not describe the deb being built.

load helpers

setup_file() {
  keys_template="$(mktemp -d)"
  export keys_template
  make_keys "$keys_template"
}

fixture_teardown_file() { rm -rf "$keys_template"; }

setup() {
  harness_stub_dir
  keys="$stubs/keys"
  cp -r "$keys_template" "$keys"
  # The keyring the derivation carries is armored (features/hm-brave/checksums-key.asc), and the
  # script dearmors it itself. The pre-release key is the foreign one.
  keyring="$keys/release.asc"
  pinned=$(cat "$keys/release.fp")
  # A .deb stand-in and the checksum line Brave publishes for it: "<hex>  <asset>".
  deb="$stubs/brave-browser_1.100.58_amd64.deb"
  head -c 4096 /dev/urandom >"$deb"
  hex=$(sha256sum "$deb" | cut -d' ' -f1)
  printf '%s  brave-browser_1.100.58_amd64.deb\n' "$hex" >"$stubs/checksum"
}

# make_keys <dir> — the release and pre-release keypair plus their armored exports. gen_key makes
# its own homedir, so no host keyring is touched. Keygen is ~0.3s per key, hence setup_file.
make_keys() {
  local home="$1"
  gen_key "$home/release" "Fixture Checksums Release" >"$home/release.fp"
  gen_key "$home/pre" "Fixture Checksums Pre Release" >"$home/pre.fp"
  GNUPGHOME="$home/release" gpg --quiet --export --armor >"$home/release.asc" 2>/dev/null
  GNUPGHOME="$home/pre" gpg --quiet --export --armor >"$home/pre.asc" 2>/dev/null
}

gen_key() {
  mkdir -p "$1"
  chmod 700 "$1"
  GNUPGHOME="$1" gpg --batch --no-tty --quiet --pinentry-mode loopback --passphrase '' --gen-key <<EOF 2>/dev/null
Key-Type: RSA
Key-Length: 2048
Key-Usage: sign
Name-Real: $2
Name-Email: checksums-release@brave.test
EOF
  GNUPGHOME="$1" gpg --list-keys --with-colons |
    awk -F: '/^pub:/ {p = 1; next} /^sub:/ {p = 0; next} /^fpr:/ && p {print $10}' | head -n1
}

# sign <home> <checksum-file> <asc-file> — a detached signature over the checksum bytes.
sign() {
  GNUPGHOME="$1" gpg --batch --no-tty --quiet --pinentry-mode loopback --passphrase '' \
    --armor --detach-sign --output "$3" "$2" 2>/dev/null
}

verify() { bash "$repo/features/hm-brave/verify.sh" "$@"; }
@test "a checksum signed by the vendored key and matching the deb passes" {
  sign "$keys/release" "$stubs/checksum" "$stubs/checksum.asc"
  run verify "$deb" "$stubs/checksum" "$stubs/checksum.asc" "$keyring" "$pinned"
  assert_status 0
  assert_out "checksum matches"
}

@test "a signature from a key the vendored keyring does not carry is refused" {
  sign "$keys/pre" "$stubs/checksum" "$stubs/checksum.asc"
  run verify "$deb" "$stubs/checksum" "$stubs/checksum.asc" "$keyring" "$pinned"
  assert_status 1
  assert_out "not signed by the vendored keyring"
}

@test "a signer outside the pinned fingerprints is refused even inside the keyring" {
  # The keyring carries both keys; only the pre-release fingerprint is pinned, so the release key
  # must not be accepted. gpg --verify alone would accept it.
  # Both keys in one keyring, as two armored exports concatenated -- the same armored shape the
  # vendored checksums-key.asc has.
  cat "$keys/release.asc" "$keys/pre.asc" >"$stubs/kr-both.asc"
  sign "$keys/release" "$stubs/checksum" "$stubs/checksum.asc"
  run verify "$deb" "$stubs/checksum" "$stubs/checksum.asc" "$stubs/kr-both.asc" "$(cat "$keys/pre.fp")"
  assert_status 1
  assert_out "not one of the pinned fingerprints"
}

@test "a checksum whose hex disagrees with the deb is refused" {
  printf '%s  brave-browser_1.100.58_amd64.deb\n' "$(sha256sum /dev/null | cut -d' ' -f1)" >"$stubs/checksum"
  sign "$keys/release" "$stubs/checksum" "$stubs/checksum.asc"
  run verify "$deb" "$stubs/checksum" "$stubs/checksum.asc" "$keyring" "$pinned"
  assert_status 1
  assert_out "does not match the deb"
}

@test "a malformed published checksum is refused" {
  printf 'not-a-hash  brave-browser_1.100.58_amd64.deb\n' >"$stubs/checksum"
  sign "$keys/release" "$stubs/checksum" "$stubs/checksum.asc"
  run verify "$deb" "$stubs/checksum" "$stubs/checksum.asc" "$keyring" "$pinned"
  assert_status 1
  assert_out "malformed published checksum"
}

@test "a missing vendored checksum or signature is refused" {
  run verify "$deb" "$stubs/nope" "$stubs/checksum.asc" "$keyring" "$pinned"
  assert_status 1
  assert_out "not readable"
}

@test "no fingerprints means nothing can sign, so the run is refused" {
  sign "$keys/release" "$stubs/checksum" "$stubs/checksum.asc"
  run verify "$deb" "$stubs/checksum" "$stubs/checksum.asc" "$keyring"
  assert_status 1
  assert_out "no pinned fingerprints"
}
