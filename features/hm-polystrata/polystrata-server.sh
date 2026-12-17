#!/usr/bin/env bash
# Serve PolyStrata's Terminal API for one model. The run config is userspace
# ($HOME/.config/polystrata/<model>.json, the engine's own JSON shape; POLYSTRATA_CONFIG_DIR
# overrides), or a model this feature never shipped a config for ($POLYSTRATA_FALLBACK_DIR/<model>.json).
# Two fields are rewritten because both are store paths only Nix knows: `exe`, and a profile path
# (`data/…` or `terminal/data/…`) into the tree the Terminal ships beside the engine. A config may
# also name the engine to run with `engine`, or carry a bare `exe` name: the wrapper resolves
# either beside POLYSTRATA_ENGINE, drops `engine`, and leaves the store path in `exe`. Every other
# field -- args, cwd, tokenizer, env -- is passed to the server verbatim.
#
# $POLYSTRATA_RUN is the store shim (bin/polystrata-cli): one exec of serve/server.py on a nix
# Python carrying its packages. The engine child resolves the config's relative paths against the
# process cwd, so the cwd is the data root and only that root's own layout is the user's to make.
set -eu

model=${1:?usage: polystrata-server <model>}
config_dir="${POLYSTRATA_CONFIG_DIR:-$HOME/.config/polystrata}"
: "${POLYSTRATA_DATA_DIR:?POLYSTRATA_DATA_DIR must name the PolyStrata data root}"
: "${POLYSTRATA_ENGINE:?POLYSTRATA_ENGINE must name the strata-poly binary}"
: "${POLYSTRATA_RUN:?POLYSTRATA_RUN must name the store shim shipped with the engine}"
: "${POLYSTRATA_FALLBACK_DIR:?POLYSTRATA_FALLBACK_DIR must name the directory of configs Nix shipped}"
host=${POLYSTRATA_HOST:-127.0.0.1}
port=${POLYSTRATA_PORT:-9933}
[ -x "$POLYSTRATA_RUN" ] || {
  echo "polystrata-server: POLYSTRATA_RUN is not executable: $POLYSTRATA_RUN" >&2
  exit 1
}

config="$config_dir/$model.json"
[ -f "$config" ] || config="$POLYSTRATA_FALLBACK_DIR/$model.json"
[ -f "$config" ] || {
  echo "polystrata-server: no run config for $model, in $config_dir or $POLYSTRATA_FALLBACK_DIR" >&2
  exit 1
}

# `engine` names a binary beside the default engine; a bare `exe` name does the same. A path in
# `exe` is stale (a config written from another tree), so the default engine stands in. The engine
# only ever sees the resolved path.
variant=$(jq -r '(.engine // (.exe | strings | select(test("/") | not)) // empty)' "$config")
exe="$POLYSTRATA_ENGINE"
if [ -n "$variant" ]; then
  exe="$(dirname "$POLYSTRATA_ENGINE")/$variant"
  [ -x "$exe" ] || {
    echo "polystrata-server: run config names engine '$variant', not executable: $exe" >&2
    exit 1
  }
fi
# A profile is the tree's own file, inside the tree the engine ships: its own bin/../share/polystrata.
# POLYSTRATA_ENGINE is a store path from the unit's Environment, so the lexical dirname needs no
# symlink resolution; the shim's own store path carries no tree -- resolving it beside
# POLYSTRATA_RUN would point at nothing. A profile the data root holds stays relative (the cwd is
# that root), so one tuned by a routing trace still wins over the store's neutral one.
tree="$(dirname "$POLYSTRATA_ENGINE")/../share/polystrata"
missing=$(jq -r '.args[]? | select(test("^(terminal/)?data/"))' "$config" | sort -u |
  while read -r p; do [ -e "$POLYSTRATA_DATA_DIR/$p" ] || printf '%s\n' "$p"; done)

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
# The root is the user's to fill but the feature's to create: a fresh host's first start must not
# die on a missing directory, and set -e keeps an unwritable parent loud.
mkdir -p "$POLYSTRATA_DATA_DIR"
cd "$POLYSTRATA_DATA_DIR"

# --engine strata is required: serve/server.py's --engine defaults to mock, which answers from
# MockEngine at its own default context instead of starting the engine at --max-context. The shim
# execs server.py directly -- it has no `serve` subcommand (that belongs to the interactive CLI).
"$POLYSTRATA_RUN" --engine strata --config "$run" --host "$host" --port "$port" &
pid=$!
trap 'rm -f "$run"' EXIT
# A stop is not a failure: llama-swap's cmdStop runs `systemctl --user stop`, and exiting 143 leaves
# the unit `failed`, so an unloaded model reads as a crash.
trap 'kill "$pid" 2>/dev/null; exit 0' TERM INT
wait "$pid"
