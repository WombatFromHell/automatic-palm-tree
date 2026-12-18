#!/usr/bin/env bash
# dsh's checksum proof, run inside the derivation (see _package.nix verifyPhase). Everything it
# reads is pinned -- the asset and the release's SHA256SUMS.txt are both tack pins, so the build
# needs no network.
#
# The manifest is pinned by hash like the asset, so it cannot be swapped for one that describes
# something else. What it catches is the template resolving to the wrong release: this repo
# publishes an x64 and an arm64 release per version, and the arm64 manifest names arm64 assets
# only, so a wrong-arch resolve finds no line for ours and fails here.
set -euo pipefail

die() {
  echo "dsh-verify: $*" >&2
  exit 1
}

[[ $# -ge 3 ]] || die "usage: verify.sh <asset> <manifest> <asset-name>"
asset=$1
manifest=$2
name=$3

for f in "$asset" "$manifest"; do
  [[ -r $f ]] || die "'$f' is not readable"
done

# The manifest line is "<hex>  <asset>". The asset name is the discriminator: it is the exact
# basename the pin's url names, arch included, so a pattern that also matches the other arch's
# asset would prove nothing.
line=$(awk -v n="$name" '$2 == n' "$manifest")
[[ -n $line ]] || die "the manifest names no '$name'"

hex=$(awk '{print $1}' <<<"$line")
[[ $hex =~ ^[0-9a-f]{64}$ ]] || die "malformed published checksum '$hex'"

actual=$(sha256sum "$asset" | cut -d' ' -f1)
[[ $hex == "$actual" ]] || die "published checksum '$hex' does not match the asset '$actual'"

echo "dsh-verify: $name checksum matches"
