#!/usr/bin/env bash
# features/hm-strata/update.sh
# Pin the newest PolyStrata release asset in the repo's tack pins.
set -euo pipefail

# --- locate the repo root, independent of where this script lives ---------
# Priority: explicit override > git toplevel of cwd > git toplevel of script dir
if [[ -n ${FLAKE_ROOT:-} ]]; then
  root=$FLAKE_ROOT
elif root=$(git rev-parse --show-toplevel 2>/dev/null); then
  :
elif root=$(git -C "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" rev-parse --show-toplevel 2>/dev/null); then
  :
else
  echo "can't find repo root; set FLAKE_ROOT" >&2
  exit 1
fi
cd "$root"

tack_dir=${TACK_DIR:-.tack}
toml=$tack_dir/pins.toml
lock=$tack_dir/pins.lock.json
[[ -f $toml ]] || {
  echo "missing $root/$toml" >&2
  exit 1
}
export TACK_DIR=$tack_dir # make sure tack agrees with the paths used here

repo=simplexai-labs/PolyStrata
pin=strata
asset_re='^strata-poly-linux-x64-hip-rdna4-[0-9a-f]+\.tar\.gz$'

# --- newest non-draft release (prereleases included) ----------------------
rel=$(gh api "repos/$repo/releases?per_page=10" --jq '[.[] | select(.draft | not)][0]')
tag=$(jq -r .tag_name <<<"$rel")

IFS=$'\t' read -r file digest url < <(
  jq -r --arg re "$asset_re" '
    [.assets[] | select(.name | test($re))][0]
    | [.name, .digest, .browser_download_url] | @tsv' <<<"$rel"
)
[[ -n ${file:-} ]] || {
  echo "no asset matching $asset_re in $tag" >&2
  exit 1
}
[[ ${digest:-null} == sha256:* ]] || {
  echo "asset $file has no sha256 digest" >&2
  exit 1
}

hex=${digest#sha256:}

# cross-check against the hash published in the release notes
jq -r .body <<<"$rel" | grep -F "$file" | grep -qF "$hex" ||
  {
    echo "release notes hash disagrees with asset digest for $file" >&2
    exit 1
  }

sri=$(nix hash convert --hash-algo sha256 --to sri "$hex")
echo "$tag: $file ($sri)"

# --- already current? ------------------------------------------------------
# Only this pin's block: every other fixed pin here also says unpack = "file".
block=$(sed -n "/^\[inputs\.${pin}\]/,/^\[/p" "$toml")
if grep -qF "$url" <<<"$block" && grep -qF "$sri" "$lock" && grep -qF 'unpack = "file"' <<<"$block"; then
  echo "already at $tag"
  exit 0
fi

# --- update the pin --------------------------------------------------------
# --unpack file, not tarball: ./_package.nix extracts this archive itself, because tack's tarball
# unpack expects a directory named after the pin and this asset has its contents at the root. If the
# lock ever says tarball again, the engine derives nothing and the feature silently serves no engine.
if grep -q "^\[inputs\.${pin}\]" "$toml"; then
  sed -i "/^\[inputs\.${pin}\]/,/^\[/ s|^url = .*|url = \"${url}\"|" "$toml"
  sed -i "/^\[inputs\.${pin}\]/,/^\[/ s|^unpack = .*|unpack = \"file\"|" "$toml"
  tack update "$pin"
else
  tack add "$pin" "$url" --fixed --unpack file
fi

# if the in-place update didn't re-fetch, redo as rm + add
if ! grep -qF "$sri" "$lock"; then
  echo "lock not updated in place; re-adding pin" >&2
  tack rm "$pin"
  tack add "$pin" "$url" --fixed --unpack file
fi

grep -qF "$sri" "$lock" ||
  {
    echo "tack-computed hash != published hash" >&2
    exit 1
  }

[[ "$(jq -r ".${pin}.unpack" "$lock")" == file ]] || {
  echo "pin ${pin} must unpack as a file" >&2
  exit 1
}

echo "pinned $pin -> $tag"
git --no-pager diff --stat -- "$tack_dir" 2>/dev/null || true
