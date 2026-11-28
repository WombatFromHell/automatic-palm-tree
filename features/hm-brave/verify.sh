#!/usr/bin/env bash
# Brave's checksum proof, run inside the derivation (see _package.nix verifyPhase). Everything it
# reads is vendored -- the deb from the store, the signed checksum and the keyring from this
# directory -- so the build needs no network.
#
# A vendored checksum, not a fetched one: a checksum pulled over the same channel as the deb proves
# nothing, and a build-phase fetch would need a hash we would have to pin anyway. lib/updater.sh
# refreshes these two files when the pin moves.
# shortcut: the vendored files stay in sync only while lib/updater.sh owns the Brave pin; once Brave
# migrates to tack (ADR-181df59203c4) the checksum comes from a tack fetch input and this script
# takes a store path instead of a repo file.
set -euo pipefail

die() {
  echo "brave-verify: $*" >&2
  exit 1
}

[[ $# -ge 4 ]] || die "usage: verify.sh <deb> <checksum> <asc> <keyring> [fingerprint...]"
deb=$1
checksum=$2
asc=$3
keyring=$4
shift 4

# An empty fingerprint list accepts no signer at all: a pin that names no key is a refusal, not an
# open door.
[[ $# -ge 1 ]] || die "no pinned fingerprints: nothing can sign '$checksum'"

for f in "$deb" "$checksum" "$asc" "$keyring"; do
  [[ -r $f ]] || die "'$f' is not readable"
done

# gpg --verify accepts a signature from ANY key in the keyring, so the signer's fingerprint is the
# real discriminator: Brave signs beta and nightly checksums with a separate key, and a key rotation
# we did not pin must fail here rather than pin silently.
tmp=$(mktemp -d)
chmod 700 "$tmp"
gpg --quiet --dearmor <"$keyring" >"$tmp/kr.gpg"
status=$(GNUPGHOME="$tmp" gpg --quiet --no-default-keyring --keyring "$tmp/kr.gpg" \
  --status-fd 1 --verify "$asc" "$checksum" 2>&1) ||
  die "the vendored checksum is not signed by the vendored keyring"
rm -rf "$tmp"

signer=$(awk '/^\[GNUPG:\] VALIDSIG/ {print $3; exit}' <<<"$status")
[[ -n $signer ]] || die "the signature names no signer fingerprint"
for fp in "$@"; do
  if [[ $signer == "$fp" ]]; then
    matched=1
    break
  fi
done
[[ ${matched:-} == 1 ]] ||
  die "signed by $signer, which is not one of the pinned fingerprints ($*)"

# Brave's checksum line is "<hex>  <asset>". The hex is the proof: a checksum from another release
# carries a different hex, so it cannot describe this deb. The asset name is only reported.
hex=$(awk '{print $1}' "$checksum")
asset=$(awk '{print $2}' "$checksum")
[[ $hex =~ ^[0-9a-f]{64}$ ]] || die "malformed published checksum '$hex'"

actual=$(sha256sum "$deb" | cut -d' ' -f1)
[[ $hex == "$actual" ]] || die "published checksum '$hex' does not match the deb '$actual'"

echo "brave-verify: $asset signed by $signer, checksum matches"
