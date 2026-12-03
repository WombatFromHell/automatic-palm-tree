#!/usr/bin/env bash
# Serve PolyStrata's Terminal API for one model. The run config is userspace
# ($STRATA_CONFIG_DIR/<model>.json, the engine's own JSON shape); the only field this script
# rewrites is `exe`, because the engine binary is a store path only Nix knows. Everything else
# — args, cwd, tokenizer, env — is passed to the Terminal verbatim.
#
# The Terminal resolves the config's relative paths against the process cwd, so the cwd is the
# data root. The repo's own layout (models/, server/terminal/) is bridged there by two symlinks
# the user makes once (Strata-data -> models/Strata-data, terminal -> server/terminal), not by
# path rewriting here: the config stays byte-identical to what PolyStrata writes.
#
# The engine runs as a child so systemd's KillMode=control-group ends both when the unit stops,
# and the rewritten config is deleted only when the API exits: the Terminal reads it at startup.
set -eu

model=${1:?usage: strata-server <model>}
: "${STRATA_CONFIG_DIR:?STRATA_CONFIG_DIR must name the directory of run configs}"
: "${STRATA_DATA_DIR:?STRATA_DATA_DIR must name the PolyStrata data root}"
: "${STRATA_ENGINE:?STRATA_ENGINE must name the strata binary}"
host=${STRATA_HOST:-127.0.0.1}
port=${STRATA_PORT:-9932}

config="$STRATA_CONFIG_DIR/$model.json"
[ -f "$config" ] || { echo "strata-server: no run config at $config" >&2; exit 1; }
terminal="$STRATA_DATA_DIR/server/terminal"
[ -d "$terminal/serve" ] || { echo "strata-server: no Terminal at $terminal" >&2; exit 1; }

run=$(mktemp)
jq -c --arg exe "$STRATA_ENGINE" '.exe = $exe' "$config" >"$run"
cd "$STRATA_DATA_DIR"

PYTHONPATH="$terminal" python3 -m serve.server --engine strata --config "$run" \
  --host "$host" --port "$port" &
pid=$!
trap 'rm -f "$run"' EXIT
trap 'kill "$pid" 2>/dev/null' TERM INT
wait "$pid"
