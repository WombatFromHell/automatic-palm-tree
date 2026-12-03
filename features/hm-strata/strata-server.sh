#!/usr/bin/env bash
# Serve PolyStrata's Terminal API for one model. The run config is userspace
# ($STRATA_CONFIG_DIR/<model>.json, the engine's own JSON shape), or the one Nix shipped for a
# model PolyStrata never wrote a config for ($STRATA_FALLBACK_DIR/<model>.json). Two fields are
# rewritten because both are store paths only Nix knows: `exe`, and any `terminal/` path. Every
# other field — args, cwd, tokenizer, env — is passed to the Terminal verbatim.
#
# The Terminal resolves the config's relative paths against the process cwd, so the cwd is the
# data root and only that root's own layout (Strata-data -> models/Strata-data) is the user's to
# make. The data root keeps no pointer to the Terminal, so a new engine rev needs no relink.
#
# The engine runs as a child so systemd's KillMode=control-group ends both when the unit stops,
# and the rewritten config is deleted only when the API exits: the Terminal reads it at startup.
set -eu

model=${1:?usage: strata-server <model>}
: "${STRATA_CONFIG_DIR:?STRATA_CONFIG_DIR must name the directory of run configs}"
: "${STRATA_DATA_DIR:?STRATA_DATA_DIR must name the PolyStrata data root}"
: "${STRATA_ENGINE:?STRATA_ENGINE must name the strata binary}"
: "${STRATA_TERMINAL:?STRATA_TERMINAL must name the Terminal shipped with the engine}"
: "${STRATA_FALLBACK_DIR:?STRATA_FALLBACK_DIR must name the directory of configs Nix shipped}"
host=${STRATA_HOST:-127.0.0.1}
port=${STRATA_PORT:-9932}

config="$STRATA_CONFIG_DIR/$model.json"
[ -f "$config" ] || config="$STRATA_FALLBACK_DIR/$model.json"
[ -f "$config" ] || {
  echo "strata-server: no run config for $model, in $STRATA_CONFIG_DIR or $STRATA_FALLBACK_DIR" >&2
  exit 1
}
terminal="$STRATA_TERMINAL"
[ -d "$terminal/serve" ] || {
  echo "strata-server: no Terminal at $terminal" >&2
  exit 1
}

run=$(mktemp)
# shortcut: a run config key the engine *writes* (expert_profile_save, log) must not start with
# terminal/, since this puts it in the read-only store; upgrade if a shipped config ever names one.
jq -c --arg exe "$STRATA_ENGINE" --arg term "$terminal" '
  .exe = $exe
  | walk(if type == "string" then sub("^terminal/"; $term + "/") else . end)
' "$config" >"$run"
cd "$STRATA_DATA_DIR"

PYTHONPATH="$terminal" python3 -m serve.server --engine strata --config "$run" \
  --host "$host" --port "$port" &
pid=$!
trap 'rm -f "$run"' EXIT
# A stop is not a failure: llama-swap's cmdStop runs `systemctl --user stop`, and exiting 143 leaves
# the unit `failed`, so an unloaded model reads as a crash.
trap 'kill "$pid" 2>/dev/null; exit 0' TERM INT
wait "$pid"
