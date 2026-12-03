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
  mkdir -p "$data/server/terminal/serve" "$cfgdir"
  # A run config in the engine's own shape, with the repo's own relative paths.
  cat >"$cfgdir/gyro-s.json" <<'EOF'
{"exe":"bin/strata","model_name":"gyro","args":["--model","models/Strata-data/packs/gyro-gyro-s"]}
EOF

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
    STRATA_ENGINE="${1-/nix/store/fake/bin/strata}" bash "$repo/features/hm-strata/strata-server.sh" gyro-s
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
  assert_out "no run config at $cfgdir/nope.json"
}

@test "strata-server refuses a data root with no Terminal" {
  rm -rf "$data/server"
  run env PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "no Terminal at $data/server/terminal"
}

# The Terminal resolves relative paths against the process cwd, so the cwd is the data root and
# PYTHONPATH is its terminal/ -- the bridge, not a path rewrite.
@test "strata-server runs the Terminal from the data root with PYTHONPATH bridged" {
  run run_wrapper
  assert_status 0
  assert_call "cwd=$data"
  assert_call "PYTHONPATH=$data/server/terminal"
  assert_call "python3 .*--engine strata"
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

# `exe` is the only field rewritten: it is a store path only Nix knows. Everything else survives
# byte-for-byte, so PolyStrata's own JSON stays the source of truth.
@test "strata-server rewrites exe and leaves every other field alone" {
  run run_wrapper /nix/store/abc-strata/bin/strata
  assert_status 0
  jq -e '.exe == "/nix/store/abc-strata/bin/strata"' "$RUN" >/dev/null
  assert_same "$(jq -c '.args' "$RUN")" "$(jq -c '.args' "$cfgdir/gyro-s.json")"
  # The stub wrote the config the Terminal was given; compare it with the userspace file.
  assert_same "$(jq -r '.model_name' "$RUN")" "$(jq -r '.model_name' "$cfgdir/gyro-s.json")"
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
