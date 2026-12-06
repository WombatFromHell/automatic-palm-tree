#!/usr/bin/env bash
# features/hm-strata/update.sh
# Move the strata pin to the newest upstream HEAD -- but only after the whole patchset still
# applies to it. The pin is rev-frozen and patch-gated: the 5 patches in features/hm-strata/patches/
# are cut against one rev, so a base bump that breaks them is a hand decision, never a silent
# move. The strata-ggml pin is not moved here: the fork's CMakeLists names the ggml rev it builds
# against, so whether ggml follows a fork move is a hand decision too.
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

repo=nasone32/Strata-EXL3-fork
branch=amd-exl3-community
pin=strata
patches=(features/hm-strata/patches/*.patch)

# --- the newest upstream HEAD ----------------------------------------------
# ls-remote, not the GitHub API: no token, no rate limit, and the ref is exactly what the pin
# fetches by rev.
rev=$(git ls-remote "https://github.com/$repo.git" "refs/heads/$branch" | cut -f1)
[[ -n ${rev:-} ]] || {
  echo "cannot resolve $branch HEAD of $repo" >&2
  exit 1
}

# --- already current? ------------------------------------------------------
# Only this pin's block: url and frozen both name the rev, and the lock resolved it.
block=$(sed -n "/^\[inputs\.${pin}\]/,/^\[/p" "$toml")
if grep -qF "$rev" <<<"$block" && grep -qF "$rev" "$lock"; then
  echo "already at $rev"
  exit 0
fi

# --- the patchset must still apply to the new HEAD --------------------------
# A scratch checkout: the pin's archive is not a working tree, and git apply needs the files
# where the build will find them. Every patch is checked before any lands -- one bad patch is a
# refusal, not a partial move (same fail-fast the derivation's patchPhase uses).
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
git clone --quiet "https://github.com/$repo.git" "$scratch/src"
git -C "$scratch/src" checkout --quiet "$rev"
for p in "${patches[@]}"; do
  git -C "$scratch/src" apply --check "$root/$p" || {
    echo "$p no longer applies to $rev; refusing to move the pin (hand decision)" >&2
    exit 1
  }
done

# --- move the pin -----------------------------------------------------------
# Both the url's rev= and frozen= name the rev; move both, then let tack re-fetch and re-freeze.
old=$(grep -oE '[0-9a-f]{40}' <<<"$block" | head -1)
[[ -n ${old:-} ]] || {
  echo "no current rev found in the $pin block of $toml" >&2
  exit 1
}
sed -i "/^\[inputs\.${pin}\]/,/^\[/ s|$old|$rev|g" "$toml"
tack update "$pin"

grep -qF "$rev" "$lock" || {
  echo "lock did not freeze $rev" >&2
  exit 1
}

echo "pinned $pin -> $rev"
git --no-pager diff --stat -- "$tack_dir" 2>/dev/null || true
