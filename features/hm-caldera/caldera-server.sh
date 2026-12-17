#!/usr/bin/env bash
# Serve Caldera's API for one model. The run config is userspace
# ($HOME/.config/caldera/<model>.json, caldera's own v2 JSON shape; CALDERA_CONFIG_DIR overrides),
# or a model this feature never shipped a config for ($CALDERA_FALLBACK_DIR/<model>.json).
# Nothing is rewritten: basalt serve reads the file natively (--config) and resolves its paths
# against the file's own directory, so fragments name packs absolutely. CALDERA_RUN is the store
# shim (bin/caldera-serve): basalt serve on a nix Python carrying the server's packages.
set -eu

model=${1:?usage: caldera-server <model>}
config_dir="${CALDERA_CONFIG_DIR:-$HOME/.config/caldera}"
: "${CALDERA_RUN:?CALDERA_RUN must name the caldera-serve shim shipped with the engine}"
: "${CALDERA_FALLBACK_DIR:?CALDERA_FALLBACK_DIR must name the directory of configs Nix shipped}"
host=${CALDERA_HOST:-127.0.0.1}
port=${CALDERA_PORT:-9934}
[ -x "$CALDERA_RUN" ] || {
  echo "caldera-server: CALDERA_RUN is not executable: $CALDERA_RUN" >&2
  exit 1
}

config="$config_dir/$model.json"
[ -f "$config" ] || config="$CALDERA_FALLBACK_DIR/$model.json"
[ -f "$config" ] || {
  echo "caldera-server: no run config for $model, in $config_dir or $CALDERA_FALLBACK_DIR" >&2
  exit 1
}

# exec, not background+wait: basalt serve exec-replaces into the Python server (which QUITs its
# engine child on SIGTERM), so the systemd unit tracks the server itself and a stop is clean.
exec "$CALDERA_RUN" --config "$config" --host "$host" --port "$port"
