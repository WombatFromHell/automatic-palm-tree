#!/usr/bin/env bash
# valinor's checksum proof, run inside the derivation (see _package.nix verifyPhase).
# Everything it reads is pinned -- the asset and the .sha256 file are both tack pins, so the
# build needs no network.
#
# The manifest is pinned by hash like the asset, so it cannot be swapped for one that describes
# something else. What it catches is the template resolving to the wrong release: this repo
# publishes an x64 and an arm64 release per version, and the arm64 manifest names arm64 assets
# only, so a wrong-arch resolve finds no line for ours.
set -euo pipefail

die() {
  echo "valinor-verify: $*" >&2
  exit 1
}

[[ $# -ge 3 ]] || die "usage: verify.sh <asset> <checksum-file> <asset-name>"
asset=$1
checksum_file=$2
name=$3

for f in "$asset" "$checksum_file"; do
  [[ -r $f ]] || die "'$f' is not readable"
done

# The manifest line is "<hex>  <asset>". The asset name is the discriminator: it is the exact
# basename the pin's url names, arch included, so a pattern that also matches the other arch's
# asset would prove nothing.
line=$(awk -v n="$name" '$2 == n' "$checksum_file")
[[ -n $line ]] || die "the checksum file names no '$name'"

hex=$(awk '{print $1}' <<<"$line")
[[ $hex =~ ^[0-9a-f]{64}$ ]] || die "malformed published checksum '$hex'"

actual=$(sha256sum "$asset" | cut -d' ' -f1)
[[ $hex == "$actual" ]] || die "published checksum '$hex' does not match the asset '$actual'"

echo "valinor-verify: $name checksum matches"
