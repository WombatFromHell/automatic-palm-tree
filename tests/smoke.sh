#!/usr/bin/env bash
# smoke.sh — check the llama-swap router changes without loading a model.
# Safe to run while inference is live: nothing here POSTs /v1/chat/completions,
# so llama-swap never starts a model cmd; the config-level server it spawns on
# port 9940 is killed on exit. Run from anywhere: ./tests/smoke.sh
set -euo pipefail
cd "$(dirname "$0")/.."

tmp="$(mktemp -d /var/mnt/data1/temp/flakeroot/smoke.XXXXXX)"
pid=""
cleanup() {
  [ -n "$pid" ] && kill -9 "$pid" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

pass() { echo "PASS: $1"; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}

# Print the built out-path of a fixture derivation (nix eval cannot return paths directly).
drv() { nix build --no-link --print-out-paths --impure --expr "$1" 2>/dev/null | tail -1; }
strataW="$(drv 'let s = import ./tests/support.nix; in (s.hmCfg (s.fixtureHost false ["hm-llamaswap" "hm-strata"] {})).features.strata.fragmentWriter')"
llamaW="$(drv 'let s = import ./tests/support.nix; in (s.hmCfg (s.fixtureHost false ["hm-llamaswap" "hm-llama"] {})).features.llama.fragmentWriter')"
shim="$(drv 'let s = import ./tests/support.nix; in (s.hmCfg (s.fixtureHost false ["hm-llamaswap"] {})).features.llamaswap.routerShim')"
[ -n "$strataW" ] && [ -n "$llamaW" ] && [ -n "$shim" ] || fail "fixture derivations did not build"

store="$tmp/.config/llama-swap"
mkdir -p "$store"
printf '{"healthCheckTimeout":300,"globalTTL":0}\n' >"$tmp/settings.json"

# 1. backend writers honour XDG_CONFIG_HOME: fragments land in the store dir
XDG_CONFIG_HOME="$tmp/.config" "$strataW/bin/strata-router-config"
XDG_CONFIG_HOME="$tmp/.config" "$llamaW/bin/llama-router-config"
[ -f "$store/strata.yaml" ] || fail "strata fragment not in $XDG_CONFIG_HOME/llama-swap"
[ -f "$store/llama.yaml" ] || fail "llama fragment not in $XDG_CONFIG_HOME/llama-swap"
pass "writers are XDG-scoped (fragments in $store)"

# 2. the shim refuses a fragment cmd that does not exist, before exec
printf 'models:\n  ghost:\n    cmd: /nix/store/definitely-absent\n    proxy: http://127.0.0.1:9940\n' >"$store/ghost.yml"
out="$("$shim/bin/llama-swap-router" -config "$tmp/settings.json" -config-dir "$store" -listen 127.0.0.1:9940 2>&1)" || true
if ! { grep -q 'ghost.yml' <<<"$out" && grep -q 'not executable' <<<"$out"; }; then fail "shim did not bail on a missing cmd"; fi
pass "shim bails on a stale cmd, naming the file"

# 3. the shim refuses duplicate model ids across files
printf 'models:\n  ghost:\n    cmd: /bin/sleep 300\n    proxy: http://127.0.0.1:9940\n' >"$store/dup.yml"
out="$("$shim/bin/llama-swap-router" -config "$tmp/settings.json" -config-dir "$store" -listen 127.0.0.1:9940 2>&1)" || true
grep -q 'duplicate models' <<<"$out" || fail "shim did not reject duplicate ids"
pass "shim rejects a duplicate model id"

# 4. a clean store serves: /v1/models is config-level, so no cmd starts
rm "$store/ghost.yml" "$store/dup.yml"
printf 'models:\n  sleepmodel:\n    cmd: /bin/sleep 300\n    proxy: http://127.0.0.1:9940\n    capabilities:\n      context: 4096\n' >"$store/ok.yml"
if ss -tln 2>/dev/null | grep -q ':9940 '; then fail "port 9940 is already in use (something else listens)"; fi
"$shim/bin/llama-swap-router" -config "$tmp/settings.json" -config-dir "$store" -listen 127.0.0.1:9940 >/dev/null 2>&1 &
pid=$!
for _ in 1 2 3 4 5 6 7 8; do
  curl -sf "http://127.0.0.1:9940/v1/models" >/dev/null 2>&1 && break
  sleep 0.5
done
curl -sf "http://127.0.0.1:9940/v1/models" | grep -q 'sleepmodel' || fail "shim did not serve /v1/models"
kill -9 "$pid" 2>/dev/null || true
pid=""
pass "shim serves a clean store (model listing only, nothing loaded)"

# 5. your real store validates, if it has any yml yet
shopt -s nullglob
storeFiles=("$HOME/.config/llama-swap"/*.yml "$HOME/.config/llama-swap"/*.yaml)
shopt -u nullglob
if [ "${#storeFiles[@]}" -gt 0 ]; then
  command -v llama-swap >/dev/null || fail "llama-swap not on PATH"
  llama-swap -config "$tmp/settings.json" -config-dir "$HOME/.config/llama-swap" -validate ||
    fail "your real store does not validate"
  pass "$HOME/.config/llama-swap validates against the router settings"
else
  pass "$HOME/.config/llama-swap has no fragments yet (nothing to validate)"
fi

# 6. the unit's ExecStart names the shim, not the raw binary
execstart="$(nix eval --impure --raw --expr 'let s = import ./tests/support.nix; cfg = s.hmCfg (s.fixtureHost false ["hm-llamaswap"] {}); in builtins.head cfg.systemd.user.services.llama-swap.Service.ExecStart')"
grep -q '/bin/llama-swap-router ' <<<"$execstart" || fail "ExecStart does not name the shim"
pass "ExecStart repins to the shim"

echo "ALL PASS"
