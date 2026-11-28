#!/usr/bin/env bash
# lib/updater.sh — generic pin updater for metadata-backed derivations.
#
# Symlink this file to features/<name>/update.sh — update-all.sh refuses a copy.
# All feature-specific config lives in the feature's metadata.json, which the
# derivation (_package.nix) reads too:
#
#   repo      "owner/name" (used for GitHub API calls)
#   kind      "sri" (fetchurl release asset) | "nar" (fetchFromGitHub source)
#   strategy  "latest" | "semver" | "none"  (how to auto-discover a newer version)
#   url       asset/archive URL template with {repo}, {version}, {arch}
#   arches    optional: nix system -> {arch} token (for multi-arch assets)
#   sigKey    optional (sri only): {source, file, fingerprints} — a signing key vendored in the
#           feature directory. When present, `<asset>.sha256` is only read after its detached
#           signature verifies against that key, and a release publishing no signature is refused.
#   channel   optional (strategy "latest" only): jq expression applied to each release, e.g.
#           '.name | startswith("Release ")'. Default selects every non-draft, non-prerelease.
#   version   pinned version/tag; for a nar pin it is the commit itself, so a
#           "none" pin is a fixed revision — it only moves when someone passes <ref>
#   hashes    nix system -> hash of the pinned asset
#   depsHashes optional: nix system -> hash of the lockfile dependency closure passed
#           to fetchPnpmDeps. A moved pin changes the lockfile, so update_to clears it
#           and the derivation fails at eval naming the recompute instead of building
#           against the previous closure.
#
# CLI contract (identical for every feature):
#   ./update.sh            # update to latest; verify pin when strategy is "none"
#   ./update.sh --check    # exit 0 if up to date and pin valid;
#                          # exit 1 if an update is available or the pin moved
#   ./update.sh <ref>      # pin an explicit version/ref, refreshing hashes
#
# Scaffolding is not a feature command — it runs on this file directly:
#   ./lib/updater.sh --install features/<name>   # symlink update.sh + empty metadata.json
#
# Dependencies: curl, jq, gpg (only when metadata.json declares sigKey), nix
# (nix-prefetch-url / nix store prefetch-file)

# Single-quoted jq filters below are intentional: the $vars are jq
# parameters bound via --arg, not shell variables.
# shellcheck disable=SC2016

set -euo pipefail

FEATURE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
META="$FEATURE_DIR/metadata.json"

die() {
  echo "error: $*" >&2
  exit 1
}

j() { jq -r "$1" "$META"; }

# --install <dir> scaffolds a new metadata-backed feature, handled before META is read
# because metadata.json does not exist yet. update.sh must be a symlink to this file
# (update-all.sh refuses a copy), so it is created here instead of hand-copied.
install_feature() {
  local dir="${1:-}"
  [[ -n $dir ]] || die "usage: lib/updater.sh --install features/<name>"
  dir="${dir#./}"
  dir="${dir%/}"
  [[ $(dirname "$dir") == features ]] || die "--install expects features/<name>, got '$dir'"
  [[ -d $dir ]] || die "no feature directory '$dir' — create it first"
  [[ ! -e $dir/update.sh ]] || die "'$dir/update.sh' already exists"
  [[ ! -e $dir/metadata.json ]] || die "'$dir/metadata.json' already exists; --install scaffolds, it does not rewrite"
  ln -s ../../lib/updater.sh "$dir/update.sh"
  jq -n '{repo: "", kind: "sri", strategy: "latest",
          url: "https://github.com/{repo}/releases/download/v{version}/CHANGE-ME.tar.gz",
          version: "", hashes: {}}' >"$dir/metadata.json"
  echo "==> Scaffolded $dir — fill in metadata.json and add the feature files." >&2
}

if [[ ${1:-} == "--install" ]]; then
  install_feature "${2:-}"
  exit 0
fi

REPO=$(j .repo)
KIND=$(j .kind)
STRATEGY=$(j .strategy)
URL=$(j .url)
# A jq expression over one release object; "true" is the no-channel case.
CHANNEL=$(j '.channel // "true"')

meta_version() { j .version; }
meta_hash() { jq -r --arg s "$1" '.hashes[$s] // ""' "$META"; }
systems() { jq -r '.hashes | keys[]' "$META"; }
arch_of() { jq -r --arg s "$1" '.arches[$s] // ""' "$META"; }

# render_url <system> <version> -> expanded asset/archive URL
# Mirrors lib/pin-meta.nix releaseAsset; tests/run.sh diffs the two byte-for-byte.
# A missing arches entry renders an empty token here instead of naming the system,
# so fetch_hash fails at the URL; the Nix side throws at eval.
render_url() {
  local u="$URL"
  u="${u//\{repo\}/$REPO}"
  u="${u//\{version\}/$2}"
  u="${u//\{arch\}/$(arch_of "$1")}"
  echo "$u"
}

# fetch_hash <url> -> hash in the format _package.nix expects
fetch_hash() {
  if [[ $KIND == nar ]]; then
    nix store prefetch-file --unpack --json "$1" | jq -r .hash
  else
    local b32
    b32=$(nix-prefetch-url --type sha256 "$1" 2>/dev/null) || return 1
    nix hash convert --hash-algo sha256 --to sri "$b32"
  fi
}

# Atomically rewrite metadata.json: meta_set <jq args...> <jq-filter>
meta_set() {
  local tmp
  tmp=$(mktemp)
  jq "$@" "$META" >"$tmp"
  mv "$tmp" "$META"
}

# exit 0 if the pinned assets still match metadata.json
verify_pin() {
  local ver sys cur actual
  ver=$(meta_version)
  for sys in $(systems); do
    cur=$(meta_hash "$sys")
    [[ -n $cur ]] || continue
    echo "==> Verifying $sys at $ver..." >&2
    actual=$(fetch_hash "$(render_url "$sys" "$ver")") || {
      echo "==> Failed to re-verify $sys at $ver." >&2
      return 1
    }
    if [[ $actual != "$cur" ]]; then
      echo "==> Pin moved for $sys at $ver: expected $cur but got $actual." >&2
      return 1
    fi
  done
  return 0
}

# Published checksum for an asset, when the release ships one (`<asset>.sha256`, "<hex>  <name>").
# Empty when there is no such asset, so a release that publishes none keeps the fetched hash.
# Only sri pins: a nar pin's hash is a NAR hash, not the file's sha256.
#
# With sigKey, the checksum file is read only after its detached signature verifies against the
# key vendored in the feature directory. Vendored, not fetched: a key fetched over the same channel
# as the checksum is trust-on-first-use again. A checksum signed by a key we do not vendor fails
# here rather than pinning it — Brave signs beta and nightly checksums with a separate key, so that
# is the channel discriminator, not GitHub's prerelease flag.
published_hash() {
  local url=$1 hex key tmp
  [[ $KIND == sri ]] || return 0
  key=$(j '.sigKey.file // ""')
  if [[ -n $key ]]; then
    [[ -e "$FEATURE_DIR/$key" ]] || die "sigKey file '$key' is not vendored in $FEATURE_DIR"
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/checksum" -- "$url.sha256" || die "release publishes no checksum for $url"
    curl -fsSL -o "$tmp/checksum.asc" -- "$url.sha256.asc" || die "release publishes no signature for $url"
    mkdir -m 700 "$tmp/gnupg"
    gpg --quiet --dearmor <"$FEATURE_DIR/$key" >"$tmp/key.gpg"
    GNUPGHOME="$tmp/gnupg" gpg --quiet --no-default-keyring --keyring "$tmp/key.gpg" \
      --verify "$tmp/checksum.asc" "$tmp/checksum" >/dev/null 2>&1 ||
      die "published checksum for $url is not signed by the vendored key '$key'"
    hex=$(awk '{print $1}' "$tmp/checksum")
    # Vendored for the derivation's verifyPhase (features/hm-brave/verify.sh): the build reads these
    # two files instead of the network, so they move with the pin.
    cp "$tmp/checksum" "$FEATURE_DIR/checksum.sha256"
    cp "$tmp/checksum.asc" "$FEATURE_DIR/checksum.sha256.asc"
    rm -rf "$tmp"
  else
    hex=$(curl -fsSL -- "$url.sha256" 2>/dev/null | awk '{print $1}') || return 0
  fi
  [[ $hex =~ ^[0-9a-f]{64}$ ]] || die "malformed published checksum '$hex' for $url"
  printf '%s' "$hex"
}

# base16 of a hash metadata.json carries as an SRI
hash_hex() { nix hash convert --hash-algo sha256 --to base16 --from sri "$1"; }

# A pin moves forward, never backward: a lower version is a typo or a downgrade of security
# fixes. Meaningless for a nar pin, whose version is a commit.
refuse_downgrade() {
  local cur="$1" ver="$2"
  [[ $KIND == sri ]] || return 0
  [[ $ver == "$cur" ]] && return 0
  [[ "$(printf '%s\n%s\n' "$cur" "$ver" | sort -V | head -n1)" == "$cur" ]] ||
    die "refusing downgrade $cur -> $ver"
}

# echo the latest auto-discoverable version, or nothing if strategy is "none"
latest_version() {
  local endpoint filter tag
  case "$STRATEGY" in
  none)
    return 0
    ;;
  latest)
    # The list endpoint plus the channel filter, not `releases/latest`: GitHub's ordering of
    # "latest" is not channel-aware for repos that publish nightly and beta releases on other
    # branches with prerelease=false (Brave does), so a nightly tag can be the newest release.
    endpoint="releases?per_page=100"
    filter='[.[] | select(.draft == false) | select(.prerelease == false) | select('"$CHANNEL"')] | sort_by(.published_at) | reverse | .[0].tag_name'
    ;;
  semver)
    endpoint="releases?per_page=20"
    filter='[.[] | select(.prerelease == false) | select(.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))][0].tag_name'
    ;;
  *) die "unknown strategy '$STRATEGY' in $META" ;;
  esac
  tag=$(
    curl -sfL -H "Accept: application/vnd.github+json" \
      ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
      "https://api.github.com/repos/${REPO}/${endpoint}" | jq -r "$filter"
  ) || die "Failed to query GitHub API"
  [[ $tag != "null" ]] || die "Could not resolve latest release for $REPO"
  printf '%s' "${tag#v}"
}

update_to() {
  local ver=$1 sys url pinHash hashes='{}'
  refuse_downgrade "$(meta_version)" "$ver"
  # Prefetch before touching metadata.json: a failed fetch leaves the pin intact.
  for sys in $(systems); do
    url=$(render_url "$sys" "$ver")
    echo "==> Prefetching $sys..." >&2
    pinHash=$(fetch_hash "$url") || die "Failed to prefetch $sys at $ver"
    echo "    -> $pinHash" >&2
    # Trust is established here, at pin time: Nix only verifies the hash it is handed.
    published=$(published_hash "$url")
    [[ -z $published || $published == "$(hash_hex "$pinHash")" ]] ||
      die "checksum mismatch for $sys at $ver: published $published, fetched $(hash_hex "$pinHash")"
    hashes=$(jq -c --arg s "$sys" --arg v "$pinHash" '.[$s] = $v' <<<"$hashes")
  done
  meta_set --arg ver "$ver" --argjson hashes "$hashes" '.version = $ver | .hashes = $hashes | if (.depsHashes | type) == "object" then .depsHashes = {} else . end'
  echo "==> Updated $META to version $ver" >&2
}

# CUR/LATEST are globals so both entry paths issue one upstream query.
update_available() {
  CUR=$(meta_version)
  LATEST=$(latest_version) || die "latest_version failed"
  [[ -n $LATEST && $LATEST != "$CUR" ]]
}

main() {
  local arg="${1:-}"
  if [[ $arg == "--check" ]]; then
    # Source-pinned (nar) features verify the pin; asset-pinned (sri) features
    # only compare versions (re-prefetching release assets is expensive and only
    # makes sense for small source archives).
    if [[ $KIND == nar ]]; then
      verify_pin || exit 1
    fi
    if update_available; then
      echo "==> Update available: $CUR -> $LATEST" >&2
      exit 1
    fi
    # A lockfile-built feature with a cleared depsHashes is not deployable until the
    # closure hash is recomputed, so --check names it rather than reporting the pin valid.
    if [[ $(jq -r 'if (.depsHashes | type) == "object" then (.depsHashes | length) else -1 end' "$META") == 0 ]]; then
      echo '==> depsHashes is empty: recompute the dependency-closure hash (fetchPnpmDeps hash="") before building.' >&2
      exit 1
    fi
    echo "==> Already up to date." >&2
    exit 0
  fi
  if [[ -n $arg ]]; then
    update_to "$arg"
    return 0
  fi
  if update_available; then
    echo "==> Updating $CUR -> $LATEST" >&2
    update_to "$LATEST"
  elif [[ $KIND == nar ]]; then
    verify_pin || exit 1
    echo "==> Pin $CUR is still valid." >&2
  else
    echo "==> Already up to date." >&2
  fi
}

# Sourced by tests/run.sh to reuse render_url; executed runs the CLI contract.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
