#!/usr/bin/env bash
# Brave re-uploads a release asset under an unchanged tag: the .sha256 payload stays and only the
# .asc changes. tack cannot see it -- a fixed pin is keyed by its tag, so `tack update`, `tack look`
# and `--accept` all answer "unchanged" -- and the build only reddens once the store fetch
# disagrees. This compares the two checksum pins against what their locked URLs serve now and
# relocks the signature when, and only when, verify.sh's own trust checks still hold: the payload
# hash is unchanged (a moved payload is not a re-sign), and the new signature names a fingerprint
# _package.nix pins. Widening the keyring or the fingerprints is never the fix.
#
# The offline gate never runs this: it is the manual recovery as one command, with the same refusals.
# usage: check-signature-drift.sh [repo-root]
set -euo pipefail

die() {
  echo "check-signature-drift: $*" >&2
  exit 1
}

root=${1:-.}
lock=$root/.tack/pins.lock.json
pkg=$root/features/hm-brave/_package.nix
keyring=$root/features/hm-brave/checksums-key.asc
for f in "$lock" "$pkg" "$keyring"; do
  [[ -r $f ]] || die "'$f' is not readable"
done
command -v jq curl openssl gpg >/dev/null || die "jq, curl, openssl and gpg must be on PATH"

# Read from the package rather than restated here: a second copy of the pins is a second answer.
# Scoped to the fingerprints block, so no other 40-hex literal in the file can become a signer.
mapfile -t fps < <(awk '/fingerprints = lib.escapeShellArgs \[/,/^  \];/' "$pkg" |
  grep -oE '"[0-9A-F]{40}"' | tr -d '"')
[[ ${#fps[@]} -ge 1 ]] || die "no pinned fingerprints in $pkg: nothing may relock a signature"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sri() { printf 'sha256-%s' "$(openssl dgst -sha256 -binary "$1" | base64 -w0)"; }
fetch() { curl -sSfL -o "$2" "$1" || die "fetching $1 failed"; }

# The payload first. A payload that moved describes a different checksum, so relocking a signature
# over it would silently accept a different deb's checksum -- the case to escalate, not to rewrite.
old_payload=$(jq -r '.["brave-checksum"].sha256' "$lock")
fetch "$(jq -r '.["brave-checksum"].url' "$lock")" "$tmp/payload"
[[ $(sri "$tmp/payload") == "$old_payload" ]] ||
  die "brave-checksum no longer hashes to the lock: the payload itself moved, which is not a re-sign. Re-examine the deb."

old=$(jq -r '.["brave-checksum-asc"].sha256' "$lock")
fetch "$(jq -r '.["brave-checksum-asc"].url' "$lock")" "$tmp/asc"
new=$(sri "$tmp/asc")
if [[ $new == "$old" ]]; then
  echo "check-signature-drift: brave-checksum-asc is in sync with $lock"
  exit 0
fi

# verify.sh's checks, over the served bytes: the vendored keyring must carry the key, and the
# signer's fingerprint must be one we pinned.
gpg --quiet --dearmor <"$keyring" >"$tmp/kr.gpg"
status=$(GNUPGHOME="$tmp" gpg --quiet --no-default-keyring --keyring "$tmp/kr.gpg" \
  --status-fd 1 --verify "$tmp/asc" "$tmp/payload" 2>&1) ||
  die "the served signature does not verify against the vendored keyring: $status"
signer=$(awk '/^\[GNUPG:\] VALIDSIG/ {print $3; exit}' <<<"$status")
[[ -n $signer ]] || die "the served signature names no signer fingerprint"
matched=
for fp in "${fps[@]}"; do
  [[ $signer == "$fp" ]] && {
    matched=1
    break
  }
done
[[ ${matched:-} == 1 ]] ||
  die "signed by $signer, which is not one of the pinned fingerprints (${fps[*]}): not relocking"

# Rewrite the one locked hash for the signature and nothing else, then prove it landed.
[[ $(grep -o -F -- "$old" "$lock" | wc -l) == 1 ]] || die "'$old' is not unique in $lock: refusing to rewrite"
sed -i "s|$old|$new|" "$lock"
[[ $(jq -r '.["brave-checksum-asc"].sha256' "$lock") == "$new" ]] || die "relock did not land"
echo "check-signature-drift: relocked brave-checksum-asc $old -> $new, signed by $signer"
