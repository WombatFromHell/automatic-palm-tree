#!/usr/bin/env bash
# Serve PolyStrata's Terminal API for one model. The run config is userspace
# ($HOME/.config/strata/<model>.json, the engine's own JSON shape; STRATA_CONFIG_DIR overrides), or
# model PolyStrata never wrote a config for ($STRATA_FALLBACK_DIR/<model>.json). Two fields are
# rewritten because both are store paths only Nix knows: `exe`, and any `terminal/` path, which
# names the tree shipped beside the runner. A config may also name the engine variant to run with
# `engine` -- a bin/ name beside the default, like "strata-qwen4": the wrapper resolves it next to
# STRATA_ENGINE, drops the field, and leaves the store path in `exe`. Every other field -- args,
# cwd, tokenizer, env -- is passed to the runner verbatim.
#
# The runner is the store one ($STRATA_RUN): it carries its own Python and ROCm env and reads the
# config at startup, so the wrapper runs no interpreter itself and the rewritten config is deleted
# only when the API exits.
#
# The engine runs as a child so systemd's KillMode=control-group ends both when the unit stops, and
# the engine resolves the config's relative paths against the process cwd, so the cwd is the data
# root and only that root's own layout (Strata-data -> models/Strata-data) is the user's to make.
set -eu

model=${1:?usage: strata-server <model>}
config_dir="${STRATA_CONFIG_DIR:-$HOME/.config/strata}"
: "${STRATA_DATA_DIR:?STRATA_DATA_DIR must name the PolyStrata data root}"
: "${STRATA_ENGINE:?STRATA_ENGINE must name the strata binary}"
: "${STRATA_RUN:?STRATA_RUN must name the store runner shipped with the engine}"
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
# build); a config without it runs the default. The engine only ever sees the resolved path.
engine=$(jq -r '.engine // empty' "$config")
exe="$STRATA_ENGINE"
if [ -n "$engine" ]; then
  exe="$(dirname "$STRATA_ENGINE")/$engine"
  [ -x "$exe" ] || {
    echo "strata-server: run config names engine '$engine', not executable: $exe" >&2
    exit 1
  }
fi
# `terminal/` names the tree the runner ships: its own bin/../src, resolved through the symlink the
# profile may point at, so the config holds the store path and not a leftover symlink target.
tree="$(dirname "$(readlink -f "$STRATA_RUN")")/../src"

run=$(mktemp)
# shortcut: a run config key the engine *writes* (expert_profile_save, log) must not start with
# terminal/, since this puts it in the read-only store; upgrade if a shipped config ever names one.
jq -c --arg exe "$exe" --arg tree "$tree" '
  del(.engine)
  | .exe = $exe
  | walk(if type == "string" then sub("^terminal/"; $tree + "/") else . end)
' "$config" >"$run"
cd "$STRATA_DATA_DIR"

"$STRATA_RUN" --config "$run" --host "$host" --port "$port" &
pid=$!
trap 'rm -f "$run"' EXIT
# A stop is not a failure: llama-swap's cmdStop runs `systemctl --user stop`, and exiting 143 leaves
# the unit `failed`, so an unloaded model reads as a crash.
trap 'kill "$pid" 2>/dev/null; exit 0' TERM INT
wait "$pid"
