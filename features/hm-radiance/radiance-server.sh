#!/usr/bin/env bash
# Serve radiance for one model. The config is userspace ($HOME/.config/radiance/<model>.yaml,
# radiance's own YAML shape; RADIANCE_CONFIG_DIR overrides), or a model this feature never shipped a
# config for ($RADIANCE_FALLBACK_DIR/<model>.yaml). Nothing is rewritten: `radiance --config` reads
# the file natively and resolves its paths itself, so fragments name packs absolutely. RADIANCE_RUN
# is the engine binary shipped with the package ($out/bin/radiance).
set -eu

model=${1:?usage: radiance-server <model>}
config_dir="${RADIANCE_CONFIG_DIR:-$HOME/.config/radiance}"
: "${RADIANCE_RUN:?RADIANCE_RUN must name the radiance binary shipped with the engine}"
: "${RADIANCE_FALLBACK_DIR:?RADIANCE_FALLBACK_DIR must name the directory of configs Nix shipped}"
[ -x "$RADIANCE_RUN" ] || {
  echo "radiance-server: RADIANCE_RUN is not executable: $RADIANCE_RUN" >&2
  exit 1
}

# Userspace configs are .yml by this repo's convention, shipped ones .yaml: try both, the router
# accepts either (it globs *.y*ml).
for ext in yaml yml; do
  config="$config_dir/$model.$ext"
  [ -f "$config" ] || continue
  break
done
[ -f "$config" ] || config="$RADIANCE_FALLBACK_DIR/$model.yaml"
[ -f "$config" ] || {
  echo "radiance-server: no config for $model, in $config_dir or $RADIANCE_FALLBACK_DIR" >&2
  exit 1
}

# exec, not background+wait: the unit tracks radiance itself, so a stop is clean and a hang is
# recoverable with `systemctl --user restart radiance-server@<model>.service`.
exec "$RADIANCE_RUN" --config "$config"
