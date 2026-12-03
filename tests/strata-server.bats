#!/usr/bin/env bats
# features/hm-strata/strata-server.sh's contract, against a PATH-stubbed python3: which run config
# it reads, the one field it rewrites, what the Terminal is launched with, and what it refuses.
# No engine, no GPU, no eval -- the stub exits immediately, so this costs ~0MB.
#
# The wiring around it (options -> units, the router YAML) is tests/strata.nix.
load helpers

setup() {
  harness_stub_dir
  export CALLS="$calls"
  export RUN="$stubs/run-record.json"

  data="$stubs/data"
  cfgdir="$stubs/config"
  # The Terminal ships inside the engine's own output. Nothing in the data root points at it: a
  # `terminal/...` path in a run config is rewritten to the store path here.
  store="$stubs/store"
  mkdir -p "$store/terminal/serve" "$cfgdir" "$data"
  export STRATA_TERMINAL="$store/terminal"
  # The engine's own shape, with both kinds of relative path: one into the repo, one into the data root.
  cat >"$cfgdir/gyro-s.json" <<'EOF'
{"exe":"bin/strata","model_name":"gyro","cwd":".","args":["--pack","models/Strata-data/packs/gyro-gyro-s","terminal/data/expert-profile.bin"],"tokenizer":"/abs/tokenizer"}
EOF
  # The config Nix ships for a model PolyStrata never wrote a config for.
  fallback="$stubs/fallback"
  mkdir -p "$fallback"
  cat >"$fallback/nix-only.json" <<'EOF'
{"args":["--pack","models/Strata-data/packs/inkling"],"tokenizer":"/abs/tokenizer","env":{"STRATA_RESIDENT_PIN":"0"}}
EOF
  export STRATA_FALLBACK_DIR="$fallback"

  # The stub records argv, cwd and PYTHONPATH, and copies the run config the wrapper handed it.
  stub python3 <<'EOF'
#!/usr/bin/env bash
echo "python3 $*" >>"$CALLS"
echo "cwd=$PWD" >>"$CALLS"
echo "PYTHONPATH=${PYTHONPATH:-}" >>"$CALLS"
prev=""
for a in "$@"; do
  [ "$prev" = "--config" ] && { echo "run=$a" >>"$CALLS"; cp "$a" "$RUN"; }
  prev="$a"
done
exit 0
EOF
}

run_wrapper() {
  PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE="${1-/nix/store/fake/bin/strata}" bash "$repo/features/hm-strata/strata-server.sh" "${2-gyro-s}"
}

# The stub call log is one string bats already holds, so a recorded field is read out of it.
recorded() { sed -n "s/^${1}=//p" "$calls"; }
assert_same() { [ "$1" = "$2" ]; }
assert_deleted() { [ ! -e "$1" ]; }
# Nothing in the script can guess where the configs live, so an unset variable is refused by name
# rather than reading a path nobody asked for.
@test "strata-server refuses when STRATA_CONFIG_DIR is not set" {
  run env -u STRATA_CONFIG_DIR PATH="$stubs:$PATH" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "STRATA_CONFIG_DIR"
}

@test "strata-server refuses a model with no run config, naming the file" {
  run env PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" nope
  assert_status 1
  assert_out "no run config for nope, in $cfgdir or $fallback"
}

# PolyStrata writes the run configs, but a model it never wrote one for gets the config Nix
# shipped, so the store copy is a fallback rather than the source.
@test "strata-server falls back to the config Nix shipped" {
  run run_wrapper /nix/store/abc-strata/bin/strata nix-only
  assert_status 0
  assert_same "$(jq -c '.args' "$RUN")" "$(jq -c '.args' "$fallback/nix-only.json")"
  jq -e '.exe == "/nix/store/abc-strata/bin/strata"' "$RUN" >/dev/null
  assert_same "$(jq -c '.env' "$RUN")" "$(jq -c '.env' "$fallback/nix-only.json")"
}

# The data root keeps no pointer to one rev, so a `terminal/` path is the one thing the wrapper
# resolves: the Terminal Nix shipped, not whatever a leftover symlink points at.
@test "strata-server rewrites a terminal/ path into the store's Terminal" {
  run run_wrapper
  assert_status 0
  jq -e --arg t "$store/terminal" '.args | index($t + "/data/expert-profile.bin") != null' "$RUN" >/dev/null
  # A path that is not the Terminal's stays relative, so the data root is still the cwd's.
  jq -e '.args | index("models/Strata-data/packs/gyro-gyro-s") != null' "$RUN" >/dev/null
}

# Nothing in the script can guess where the store configs live either.
@test "strata-server refuses when STRATA_FALLBACK_DIR is not set" {
  run env -u STRATA_FALLBACK_DIR PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "STRATA_FALLBACK_DIR"
}
@test "strata-server refuses when STRATA_TERMINAL names no Terminal" {
  rm -rf "$store/terminal"
  run env PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "no Terminal at $store/terminal"
}

# The Terminal resolves relative paths against the process cwd, so the cwd is the data root and
# PYTHONPATH is its terminal/ -- the bridge, not a path rewrite.
@test "strata-server runs the Terminal from the data root with PYTHONPATH bridged" {
  run run_wrapper
  assert_status 0
  assert_call "cwd=$data"
  assert_call "PYTHONPATH=$store/terminal"
  assert_call "python3 .*--engine strata"
}

@test "strata-server refuses when STRATA_TERMINAL is not set" {
  run env -u STRATA_TERMINAL PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "STRATA_TERMINAL"
}

# Host and port are what the unit's Environment says, so ports are configuration, not script text.
@test "strata-server passes the host and port it was given" {
  run env PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata STRATA_HOST=0.0.0.0 STRATA_PORT=9933 \
    bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 0
  assert_call "--host 0.0.0.0"
  assert_call "--port 9933"
}

# `exe` and any `terminal/` path are rewritten because both are store paths only Nix knows.
# Everything else survives, so PolyStrata's own JSON stays the source of truth.
@test "strata-server rewrites exe and leaves every other field alone" {
  run run_wrapper /nix/store/abc-strata/bin/strata
  assert_status 0
  jq -e '.exe == "/nix/store/abc-strata/bin/strata"' "$RUN" >/dev/null
  # The stub wrote the config the Terminal was given; compare it with the userspace file.
  assert_same "$(jq -r '.model_name' "$RUN")" "$(jq -r '.model_name' "$cfgdir/gyro-s.json")"
  assert_same "$(jq -c '.cwd' "$RUN")" "$(jq -c '.cwd' "$cfgdir/gyro-s.json")"
  assert_same "$(jq -c '.tokenizer' "$RUN")" "$(jq -c '.tokenizer' "$cfgdir/gyro-s.json")"
}

# The rewritten config is a temp file the Terminal has already read; leaving it behind would put a
# store path in a userspace directory.
@test "strata-server deletes the run config it rewrote" {
  run run_wrapper
  assert_status 0
  assert_deleted "$(recorded run)"
}

# The userspace config must never be touched by the rewrite.
@test "strata-server leaves the userspace run config untouched" {
  before=$(cat "$cfgdir/gyro-s.json")
  run run_wrapper /nix/store/abc-strata/bin/strata
  assert_status 0
  assert_same "$before" "$(cat "$cfgdir/gyro-s.json")"
  assert_same "bin/strata" "$(jq -r '.exe' "$cfgdir/gyro-s.json")"
}

# llama-swap's cmdStop runs `systemctl --user stop`, and an engine that dies from the signal makes the
# wrapper exit 143, which leaves the unit `failed`: the model was unloaded fine, but the unit now reads
# as a crash. A stop must exit 0.
@test "strata-server exits 0 when it is asked to stop" {
  # An engine that ignores the signal instead of handling it, which is what strata does.
  stub python3 <<'EOF'
#!/usr/bin/env bash
prev=""
for a in "$@"; do
  [ "$prev" = "--config" ] && { echo "run=$a" >>"$CALLS"; cp "$a" "$RUN"; }
  prev="$a"
done
sleep 30
EOF
  PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata \
    bash "$repo/features/hm-strata/strata-server.sh" gyro-s >/dev/null 2>&1 &
  wrapper=$!
  until [ -s "$calls" ]; do sleep 0.1; done
  kill -TERM "$wrapper"
  # bats aborts a test on a failed command, so the status is captured rather than asserted inline.
  status=0
  wait "$wrapper" || status=$?
  assert_status "$status" 0
  assert_deleted "$(recorded run)"
}
