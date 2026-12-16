#!/usr/bin/env bats
# features/hm-strata/strata-server.sh's contract, against a stubbed store runner: which run config
# it reads, the fields it rewrites, what the runner is launched with, and what it refuses. The
# runner carries its own Python + ROCm env, so the wrapper needs no interpreter on PATH.
#
# The wiring around it (options -> units, the router YAML) is tests/strata.nix.
load helpers

setup() {
  harness_stub_dir
  export CALLS="$calls"
  export RUN="$stubs/run-record.json"

  data="$stubs/data"
  cfgdir="$stubs/config"
  # The runner and the tree ship inside the engine's own output, beside each other. Nothing in the
  # data root points at them: a `data/...` path in a run config is rewritten to the store path here.
  store="$stubs/store"
  mkdir -p "$store/bin" "$store/src" "$cfgdir" "$data"
  export STRATA_RUN="$store/bin/strata-cli"
  # The engine's own shape, with both kinds of relative path: one into the repo, one into the data root.
  cat >"$cfgdir/gyro-s.json" <<'EOF'
{"exe":"bin/strata","model_name":"gyro","cwd":".","args":["--pack","models/Strata-data/packs/gyro-gyro-s","data/expert-profile.bin"],"tokenizer":"/abs/tokenizer"}
EOF
  # The config Nix ships for a model Strata never wrote a config for.
  fallback="$stubs/fallback"
  mkdir -p "$fallback"
  cat >"$fallback/nix-only.json" <<'EOF'
{"args":["--pack","models/Strata-data/packs/inkling"],"tokenizer":"/abs/tokenizer","env":{"STRATA_RESIDENT_PIN":"0"}}
EOF
  export STRATA_FALLBACK_DIR="$fallback"

  # The runner records argv, cwd and copies the run config the wrapper handed it.
  cat >"$STRATA_RUN" <<'EOF'
#!/usr/bin/env bash
echo "runner $*" >>"$CALLS"
echo "cwd=$PWD" >>"$CALLS"
prev=""
for a in "$@"; do
  [ "$prev" = "--config" ] && { echo "run=$a" >>"$CALLS"; cp "$a" "$RUN"; }
  prev="$a"
done
exit 0
EOF
  chmod +x "$STRATA_RUN"
}

run_wrapper() {
  PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE="${1-/nix/store/fake/bin/strata}" bash "$repo/features/hm-strata/strata-server.sh" "${2-gyro-s}"
}

# The stub call log is one string bats already holds, so a recorded field is read out of it.
recorded() { sed -n "s/^${1}=//p" "$calls"; }
assert_same() { [ "$1" = "$2" ]; }
assert_deleted() { [ ! -e "$1" ]; }
# The config dir is a runtime concern: the unit sets no STRATA_CONFIG_DIR, so the script resolves
# $HOME/.config/strata itself. An explicit STRATA_CONFIG_DIR still wins -- every other test here
# sets it and finds its config there, with the real HOME in the background.
@test "strata-server resolves $HOME/.config/strata when STRATA_CONFIG_DIR is not set" {
  home="$stubs/home"
  mkdir -p "$home/.config/strata"
  cp "$cfgdir/gyro-s.json" "$home/.config/strata/"
  run env -u STRATA_CONFIG_DIR HOME="$home" PATH="$stubs:$PATH" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 0
  assert_same "$(jq -r '.model_name' "$RUN")" "gyro"
}

@test "strata-server refuses when the resolved config dir holds no run config, naming it" {
  run env -u STRATA_CONFIG_DIR HOME="$stubs/no-home" PATH="$stubs:$PATH" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "no run config for gyro-s, in $stubs/no-home/.config/strata or $fallback"
}

@test "strata-server refuses a model with no run config, naming the file" {
  run env PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" nope
  assert_status 1
  assert_out "no run config for nope, in $cfgdir or $fallback"
}

# Strata writes the run configs, but a model it never wrote one for gets the config Nix
# shipped, so the store copy is a fallback rather than the source.
@test "strata-server falls back to the config Nix shipped" {
  run run_wrapper /nix/store/abc-strata/bin/strata nix-only
  assert_status 0
  assert_same "$(jq -c '.args' "$RUN")" "$(jq -c '.args' "$fallback/nix-only.json")"
  jq -e '.exe == "/nix/store/abc-strata/bin/strata"' "$RUN" >/dev/null
  assert_same "$(jq -c '.env' "$RUN")" "$(jq -c '.env' "$fallback/nix-only.json")"
}

# Nothing in the script can guess where the store tree lives either: a profile (`data/…` or
# `terminal/data/…`) resolves beside the engine (bin/../src) -- the runner's own store path carries no src/.
@test "strata-server rewrites a data/ path into the store's tree" {
  run run_wrapper "$store/bin/strata"
  assert_status 0
  jq -e --arg t "$store/bin/../src" '.args | index($t + "/terminal/data/expert-profile.bin") != null' "$RUN" >/dev/null
  # A path that is not the tree's stays relative, so the data root is still the cwd's.
  jq -e '.args | index("models/Strata-data/packs/gyro-gyro-s") != null' "$RUN" >/dev/null
  jq -e --arg t "$store/bin/../src" '.args | index($t + "/terminal/data/expert-profile.bin") != null' "$RUN" >/dev/null
}

# A profile the data root holds wins over the store's neutral one, so a profile tuned by a routing
# trace is used rather than the one the store ships.
@test "strata-server leaves a profile the data root holds relative" {
  mkdir -p "$data/data"
  touch "$data/data/expert-profile.bin"
  run run_wrapper "$store/bin/strata"
  assert_status 0
  jq -e '.args | index("data/expert-profile.bin") != null' "$RUN" >/dev/null
  jq -e --arg t "$store/bin/../src" '.args | index($t + "/terminal/data/expert-profile.bin") == null' "$RUN" >/dev/null
}

# The path a repo-rooted server config writes is the same file from the terminal's cwd.
@test "strata-server rewrites a terminal/data profile into the store's tree" {
  cat >"$cfgdir/term-s.json" <<'EOF'
{"exe":"bin/strata","args":["--pack","models/Strata-data/packs/gyro-gyro-s","terminal/data/expert-profile.bin"]}
EOF
  run run_wrapper "$store/bin/strata" term-s
  assert_status 0
  jq -e --arg t "$store/bin/../src" '.args | index($t + "/terminal/data/expert-profile.bin") != null' "$RUN" >/dev/null
}

# Nothing in the script can guess where the store configs live either.
@test "strata-server refuses when STRATA_FALLBACK_DIR is not set" {
  run env -u STRATA_FALLBACK_DIR PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "STRATA_FALLBACK_DIR"
}
@test "strata-server refuses when STRATA_RUN is not executable" {
  chmod -x "$STRATA_RUN"
  run env PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "STRATA_RUN is not executable"
}

# The runner resolves relative paths against the process cwd, so the cwd is the data root, and the
# rewritten config is handed to the store runner -- the wrapper runs no interpreter itself.
@test "strata-server hands off to the store runner from the data root" {
  run run_wrapper
  assert_status 0
  assert_call "cwd=$data"
  assert_call "runner .*--config"
  # serve/server.py's --engine defaults to mock, so the real engine has to be named: without it
  # the unit answers from MockEngine at the default 32768-token context.
  assert_call "runner serve --engine strata"
  # The default host and port reach the runner too, so the unit's Environment is not the only source.
  assert_call "runner .*--host 127.0.0.1 --port 9932"
}

@test "strata-server refuses when STRATA_RUN is not set" {
  run env -u STRATA_RUN PATH="$stubs:$PATH" STRATA_CONFIG_DIR="$cfgdir" STRATA_DATA_DIR="$data" \
    STRATA_ENGINE=/nix/store/fake/bin/strata bash "$repo/features/hm-strata/strata-server.sh" gyro-s
  assert_status 1
  assert_out "STRATA_RUN"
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

# `exe` and any `data/` path are rewritten because both are store paths only Nix knows.
# Everything else survives, so Strata's own JSON stays the source of truth.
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
  # A runner that ignores the signal instead of handling it, which is what strata does.
  cat >"$STRATA_RUN" <<'EOF'
#!/usr/bin/env bash
prev=""
for a in "$@"; do
  [ "$prev" = "--config" ] && { echo "run=$a" >>"$CALLS"; cp "$a" "$RUN"; }
  prev="$a"
done
sleep 30
EOF
  chmod +x "$STRATA_RUN"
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

# The Qwen4-35B model needs the derivation's STRATA_QWEN4_35B build: the config names the engine
# variant by its bin/ name, the wrapper resolves it beside the default, and the engine only ever
# sees a store path in `exe` -- never the config's own `engine` field.
@test "strata-server resolves a named engine variant beside the default engine" {
  printf '#!/bin/sh\n' >"$store/bin/strata-qwen4"
  chmod +x "$store/bin/strata-qwen4"
  cat >"$cfgdir/qwen4.json" <<'EOF'
{"engine":"strata-qwen4","exe":"stale/temp-tree/strata","args":["--mtp","mtp-rt"]}
EOF
  run run_wrapper "$store/bin/strata" qwen4
  assert_status 0
  jq -e --arg e "$store/bin/strata-qwen4" '.exe == $e' "$RUN" >/dev/null
  jq -e 'has("engine") | not' "$RUN" >/dev/null
  assert_same "$(jq -r '.args | join(" ")' "$RUN")" "--mtp mtp-rt"
}

@test "strata-server refuses an engine variant that is not executable" {
  cat >"$cfgdir/bogus.json" <<'EOF'
{"engine":"strata-bogus","args":[]}
EOF
  run run_wrapper "$store/bin/strata" bogus
  assert_status 1
  assert_out "strata-bogus"
}

# The run configs Strata writes for Qwen4 name the variant in `exe` itself (a bare bin/ name,
# no `engine` field): the wrapper must resolve it beside the default engine, never hand the
# flash_next build a q4_lite model -- that engine refuses the 40-layer pack at load and the unit
# dies with `the engine exited before it was ready`.
@test "strata-server resolves a bare exe name as an engine variant beside the default" {
  printf '#!/bin/sh\n' >"$store/bin/strata-qwen4"
  chmod +x "$store/bin/strata-qwen4"
  cat >"$cfgdir/gguf.json" <<'EOF'
{"exe":"strata-qwen4","args":["--pack","p"]}
EOF
  run run_wrapper "$store/bin/strata" gguf
  assert_status 0
  jq -e --arg e "$store/bin/strata-qwen4" '.exe == $e' "$RUN" >/dev/null
}

@test "strata-server refuses a bare exe name that is not executable" {
  cat >"$cfgdir/bare.json" <<'EOF'
{"exe":"strata-bogus","args":[]}
EOF
  run run_wrapper "$store/bin/strata" bare
  assert_status 1
  assert_out "strata-bogus"
}

# A `exe` that is a path (what Strata writes from its own tree) is not a variant name: the
# default engine stands in, so a stale relative path never reaches the engine.
@test "strata-server treats a path-shaped exe as stale and runs the default engine" {
  cat >"$cfgdir/pathexe.json" <<'EOF'
{"exe":"build-exl3-hip/strata","args":[]}
EOF
  run run_wrapper /nix/store/abc-strata/bin/strata pathexe
  assert_status 0
  jq -e '.exe == "/nix/store/abc-strata/bin/strata"' "$RUN" >/dev/null
}
