#!/usr/bin/env bats
# The userspace-file -> fragment -> fork/exec path, against the llama-swap the repo pins.
#
# Nothing here loads a GGUF: the fork/exec tests point cmd at a stub that prints a fake OpenAI
# response, and the runner test names a model file that does not exist, so llama.cpp exits before it
# touches the card. The unit tests use transient units, so no model unit is ever started.

load helpers

setup() {
  harness_stub_dir
  for c in llama-swap jq systemctl systemd-run llama-router-config llama-router-keep llama-server-run; do
    command -v "$c" >/dev/null || skip "no $c on PATH: hm-llama and hm-llamaswap are not deployed"
  done
}

teardown() {
  # A test that fails mid-way leaves its llama-swap and its fake server behind; both are scoped to
  # this test's tmpdir, so nothing here can touch the deployed llama-swap.service.
  systemctl --user stop llama-server@bats-keep.service 2>/dev/null || true
  rm -rf "$HOME/.config/systemd/user/llama-server@bats-keep.service.d"
  [ -n "${pid:-}" ] && kill -9 "$pid" 2>/dev/null || true
  pkill -f "$BATS_TEST_TMPDIR" 2>/dev/null || true
  harness_teardown
}

# A stand-in llama.cpp: answers /v1/models, stays alive until something kills it, and records its pid
# so cmdStop can name it. Nothing here touches a GGUF or the card.
fake_server() {
  local script="$1/fake-server"
  cat >"$script" <<'PY'
#!/usr/bin/env python3
import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Fake(BaseHTTPRequestHandler):
    def do_GET(self):
        self._reply()

    def do_POST(self):
        self._reply()

    def _reply(self):
        body = json.dumps({"object": "list", "data": [{"object": "model", "id": "stub"}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


open(sys.argv[2], "w").write(str(os.getpid()))
HTTPServer(("127.0.0.1", int(sys.argv[1])), Fake).serve_forever()
PY
  chmod +x "$script"
  printf '%s\n' "$script"
}

@test "the writer renders models.json into router entries the router can load" {
  # The writer writes into $XDG_RUNTIME_DIR/<fragment dir>, the router's -config-dir; the models file
  # is the only argument it takes.
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR/run"
  mkdir -p "$XDG_RUNTIME_DIR"
  file="$XDG_RUNTIME_DIR/models.json"
  frag="$XDG_RUNTIME_DIR/llamaswap/llama.yaml"
  printf '{"models":{"plain":{"args":["--model","/m1.gguf"],"ttl":45},"own":{"args":["--model","/m2.gguf","--port","9940"]}}}' >"$file"

  llama-router-config "$file"
  run test -f "$frag"
  assert_status 0

  # cmd is the keep program, not the server: a program that starts a unit and exits reads to
  # llama-swap as "upstream command exited prematurely".
  run jq -r '.models.plain.cmd' "$frag"
  assert_out 'llama-router-keep plain'
  run jq -r '.models.plain.cmdStop' "$frag"
  assert_out 'systemctl --user stop llama-server@plain.service'

  # The proxy is aimed at this feature's port, and an entry's own --port wins. The port is not
  # repeated in cmd, and PORT is never interpolated.
  run jq -r '.models.plain.proxy' "$frag"
  assert_out 'http://127.0.0.1:9933'
  run jq -r '.models.own.proxy' "$frag"
  assert_out 'http://127.0.0.1:9940'
  run jq -r '.models.plain.ttl' "$frag"
  assert_out '45'
  run grep -- '9933' "$frag"
  assert_out_count '9933' 1
  assert_no_out 'PORT'

  # `models` only: a second source for a top-level scalar is a merge error.
  run jq -r 'keys' "$frag"
  assert_out 'models'
  assert_no_out 'routing'

  # A rewrite only when the rendered list changed, because a reload unloads the model that is
  # serving.
  before=$(stat -c %Y "$frag")
  sleep 1
  llama-router-config "$file"
  run test "$before" = "$(stat -c %Y "$frag")"
  assert_status 0

  # models.json gone: the fragment goes away rather than naming GGUFs the host no longer has.
  rm "$file"
  llama-router-config "$file"
  run test ! -e "$frag"
  assert_status 0
}

@test "llama-swap fork/execs cmd, proxies it, and stops it with cmdStop" {
  dir="$BATS_TEST_TMPDIR/llama"
  mkdir -p "$dir"
  fake="$(fake_server "$dir")"

  # cmdStop is exec'd, not run through a shell, so it must be a plain command: `kill $(cat pid)` exits
  # 1 and leaves the upstream holding the port.
  printf '{"models":{"swap":{"cmd":"%s 9912 %s/pid","cmdStop":"pkill -f %s","proxy":"http://127.0.0.1:9912"}}}' "$fake" "$dir" "$fake" >"$dir/frag.yaml"
  llama-swap -config "$dir/frag.yaml" -listen 127.0.0.1:9911 &
  pid=$!
  for _ in 1 2 3 4 5 6 7 8; do
    if curl -sf "http://127.0.0.1:9911/v1/models" >/dev/null 2>&1; then break; fi
    sleep 1
  done

  # A request is what loads the model: llama-swap answers /v1/models from its own config, so the
  # upstream only starts when something asks it for a completion.
  run curl -sf -X POST "http://127.0.0.1:9911/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"swap","messages":[{"role":"user","content":"hi"}]}'
  assert_status 0
  assert_out '"id": "stub"'

  # The upstream is llama-swap's own child, not something the test started.
  run pgrep -P "$pid"
  assert_status 0

  # cmdStop is what ends it: llama-swap runs it when the model is swapped out, and the child it
  # watched is gone with it.
  run pkill -0 -f "$fake"
  assert_status 0
  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  run pkill -f "$fake"
  assert_status 0
  run pgrep -f "$fake"
  assert_status 1
}

@test "an idle model is unloaded after its ttl" {
  dir="$BATS_TEST_TMPDIR/llama"
  mkdir -p "$dir"
  fake="$(fake_server "$dir")"

  printf '{"models":{"swap":{"cmd":"%s 9913 %s/pid","cmdStop":"pkill -f %s","proxy":"http://127.0.0.1:9913","ttl":1}}}' "$fake" "$dir" "$fake" >"$dir/frag.yaml"
  llama-swap -config "$dir/frag.yaml" -listen 127.0.0.1:9914 &
  pid=$!
  for _ in 1 2 3 4 5 6 7 8; do
    if curl -sf "http://127.0.0.1:9914/v1/models" >/dev/null 2>&1; then break; fi
    sleep 1
  done

  curl -sf -X POST "http://127.0.0.1:9914/v1/chat/completions" -H 'Content-Type: application/json' -d '{"model":"swap","messages":[{"role":"user","content":"hi"}]}' >/dev/null 2>&1
  run pgrep -f "$fake"
  assert_status 0

  # Idle past the ttl: llama-swap runs cmdStop itself, so the unload needs no systemctl here.
  sleep 4
  run pgrep -f "$fake"
  assert_status 1

  kill -9 "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

@test "the keep program holds llama-swap's child open for the unit's lifetime" {
  # The keep program waits on llama-server@<model>.service, and the installed template is the only
  # unit it will wait on, so the instance is overridden to sleep instead of loading a GGUF.
  drop="$HOME/.config/systemd/user/llama-server@bats-keep.service.d"
  mkdir -p "$drop"
  printf '[Service]\nExecStart=\nExecStart=sleep 30\n' >"$drop/test-sleep.conf"
  systemctl --user daemon-reload
  systemctl --user start llama-server@bats-keep.service
  run test "$(systemctl --user is-active llama-server@bats-keep.service)" = active
  assert_status 0

  llama-router-keep bats-keep &
  keep_pid=$!
  sleep 2
  run test -n "$(ps -p "$keep_pid" -o pid= 2>/dev/null)"
  assert_status 0

  # The child ends when the unit does, so llama-swap sees the upstream stop rather than a child that
  # exited while the server was still running.
  systemctl --user stop llama-server@bats-keep.service
  for _ in 1 2 3 4 5; do
    if [ -z "$(ps -p "$keep_pid" -o pid= 2>/dev/null)" ]; then break; fi
    sleep 1
  done
  run test -z "$(ps -p "$keep_pid" -o pid= 2>/dev/null)"
  assert_status 0
}

@test "the runner turns a models.json entry into llama serve arguments" {
  dir="$BATS_TEST_TMPDIR/llama"
  mkdir -p "$dir"
  printf '{"models":{"own":{"args":["--model","/nonexistent.gguf","--port","9940"]},"plain":{"args":["--model","/other.gguf"]}}}' >"$dir/models.json"

  # Traced so the exec line is visible: the entry's --port wins and is passed once, an entry with no
  # --port gets the feature's port, and the args reach llama.cpp in order.
  run env LLAMA_MODELS_FILE="$dir/models.json" bash -x "$(command -v llama-server-run)" own
  assert_status 1
  assert_out 'serve --port 9940 --model /nonexistent.gguf'
  assert_no_out '--port 9940 --port'
  assert_out 'failed to open GGUF file'

  run env LLAMA_MODELS_FILE="$dir/models.json" bash -x "$(command -v llama-server-run)" plain
  assert_status 1
  assert_out 'serve --port 9933 --model /other.gguf'

  # An entry the file does not name is a clear failure, not a server started with no model.
  run env LLAMA_MODELS_FILE="$dir/models.json" llama-server-run absent
  assert_status 1
  assert_out 'no entry for absent'
}
