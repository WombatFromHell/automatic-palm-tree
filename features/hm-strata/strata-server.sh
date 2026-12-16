#!/usr/bin/env bash
# Serve Strata's Terminal API for one model. The run config is userspace
# ($HOME/.config/strata/<model>.json, the engine's own JSON shape; STRATA_CONFIG_DIR overrides), or
# model Strata never wrote a config for ($STRATA_FALLBACK_DIR/<model>.json). Two fields are
# rewritten because both are store paths only Nix knows: `exe`, and a profile path (`data/…` or
# names the tree shipped beside the engine. A config may also name the engine variant to run with
# `engine`, or carry a bare `exe` name -- what Strata's own Qwen4 configs do: the wrapper resolves
# either beside STRATA_ENGINE, drops `engine`, and leaves the store path in `exe`. Every other field -- args,
# cwd, tokenizer, env -- is passed to the CLI verbatim.
#
# $STRATA_RUN is the store CLI (the fork flake's strata-cli): it carries its own Python and
# ROCm env, is invoked here with `serve`, and reads the config at startup, so the wrapper runs no
# interpreter itself and the rewritten config is deleted only when the API exits.
#
# The engine runs as a child so systemd's KillMode=control-group ends both when the unit stops, and
# the engine resolves the config's relative paths against the process cwd, so the cwd is the data
# root and only that root's own layout (Strata-data -> models/Strata-data) is the user's to make.
set -eu

model=${1:?usage: strata-server <model>}
config_dir="${STRATA_CONFIG_DIR:-$HOME/.config/strata}"
: "${STRATA_DATA_DIR:?STRATA_DATA_DIR must name the Strata data root}"
: "${STRATA_ENGINE:?STRATA_ENGINE must name the strata binary}"
: "${STRATA_RUN:?STRATA_RUN must name the store CLI shipped with the engine}"
: "${STRATA_FALLBACK_DIR:?STRATA_FALLBACK_DIR must name the directory of configs Nix shipped}"
host=${STRATA_HOST:-127.0.0.1}
port=${STRATA_PORT:-9932}
[ -x "$STRATA_RUN" ] || {
  echo "strata-server: STRATA_RUN is not executable: $STRATA_RUN" >&2
  exit 1
}

config="$config_dir/$model.json"
[ -f "$config" ] || config="$STRATA_FALLBACK_DIR/$model.json"
[ -f "$config" ] || {
  echo "strata-server: no run config for $model, in $config_dir or $STRATA_FALLBACK_DIR" >&2
  exit 1
}

# `engine` names a variant binary beside the default engine (e.g. strata-qwen4, the Qwen4-35B
# build); a bare `exe` name does the same, since the configs Strata writes carry the variant in
# `exe` and no `engine` field -- handing those the default flash engine dies at load (it refuses
# the 40-layer pack). A path in `exe` is stale (Strata writes it from its own tree), so the
# default engine stands in. The engine only ever sees the resolved path.
variant=$(jq -r '(.engine // (.exe | strings | select(test("/") | not)) // empty)' "$config")
exe="$STRATA_ENGINE"
if [ -n "$variant" ]; then
  exe="$(dirname "$STRATA_ENGINE")/$variant"
  [ -x "$exe" ] || {
    echo "strata-server: run config names engine '$variant', not executable: $exe" >&2
    exit 1
  }
fi
# A profile is the tree's own file, inside the tree the engine ships: its own bin/../src. STRATA_ENGINE
# is a store path from the unit's Environment, so the lexical dirname needs no symlink resolution;
# the runner's own store path carries no src/ -- resolving the tree beside STRATA_RUN would point at
# nothing. A profile the data root holds stays relative (the cwd is that root), so one tuned by a
# routing trace still wins over the store's neutral one.
tree="$(dirname "$STRATA_ENGINE")/../src"
missing=$(jq -r '.args[]? | select(test("^(terminal/)?data/"))' "$config" | sort -u |
  while read -r p; do [ -e "$STRATA_DATA_DIR/$p" ] || printf '%s\n' "$p"; done)

run=$(mktemp)
# shortcut: a run config key the engine *writes* (expert_profile_save, log) must not start with
# data/, since this puts it in the read-only store; upgrade if a shipped config ever names one.
jq -c --arg exe "$exe" --arg tree "$tree" --arg missing "$missing" '
  ($missing | split("\n") | map(select(. != ""))) as $names
  | del(.engine)
  | .exe = $exe
  | walk(. as $x | if type == "string" and ($names | index($x)) != null
         then $tree + "/terminal/" + ($x | sub("^terminal/"; "")) else $x end)
' "$config" >"$run"
cd "$STRATA_DATA_DIR"

# --engine strata is required: serve/server.py's --engine defaults to mock, which answers from
# MockEngine at its own default context (32768) instead of starting the engine at --max-context.
"$STRATA_RUN" serve --engine strata --config "$run" --host "$host" --port "$port" &
pid=$!
trap 'rm -f "$run"' EXIT
# A stop is not a failure: llama-swap's cmdStop runs `systemctl --user stop`, and exiting 143 leaves
# the unit `failed`, so an unloaded model reads as a crash.
trap 'kill "$pid" 2>/dev/null; exit 0' TERM INT
wait "$pid"
