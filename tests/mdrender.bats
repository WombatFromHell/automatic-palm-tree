#!/usr/bin/env bats
# tests/mdrender.bats: the preview's contract against a live server. It runs the real app, which
# brings its own node and cmark-gfm, so it costs a build and a port — which is why it is not in
# tests/run.sh (that gate evaluates and stubs only). Run it with `bats tests/mdrender.bats`.
load helpers

setup() {
  harness_stub_dir
  docs="$(mktemp -d)"
  cat >"$docs/README.md" <<'EOF'
# One

| a | b |
|---|---|

```mermaid
flowchart TD
  a --> b
```
EOF
  printf '# Two\n' >"$docs/DESIGN.md"
  printf 'secret\n' >"$docs/private.md"
  # A fresh port per test: a server left behind by an earlier one must not answer these requests.
  port=$((8100 + RANDOM % 800))
}

teardown() {
  # `nix run` wraps the app, so node is a grandchild: match it by its own argv instead.
  pkill -f 'node --input-type=module' 2>/dev/null || true
  kill "$server_pid" 2>/dev/null || true
  rm -rf "$stubs" "$docs"
}

serve() {
  cd "$docs" || return 1
  PORT="$port" nix run "$repo#mdrender" -- README.md DESIGN.md >"$stubs/server.log" 2>&1 &
  server_pid=$!
  for _ in {1..30}; do
    curl -fs -o /dev/null "http://127.0.0.1:$port/README.html" && return 0
    sleep 0.3
  done
  cat "$stubs/server.log"
  return 1
}

status_of() { curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port$1"; }

@test "the allowlisted doc renders with a table, a nav link and a diagram block" {
  serve
  run curl -s "http://127.0.0.1:$port/README.html"
  assert_status 0
  assert_out "<table>"
  assert_out 'href="/DESIGN.html"'
  assert_out 'class="language-mermaid"'
}

@test "a doc nobody asked for is not reachable" {
  serve
  run status_of /private.html
  assert_out "404"
}

@test "the root lists the served docs and nothing else" {
  serve
  run curl -s "http://127.0.0.1:$port/"
  assert_status 0
  assert_out 'href="/README.html"'
  assert_out 'href="/DESIGN.html"'
  assert_no_out "private"
}

@test "the pinned bundle is served as JavaScript" {
  serve
  run curl -sI "http://127.0.0.1:$port/mermaid.min.js"
  assert_out "application/javascript"
}

@test "editing a doc pushes a reload to an open page" {
  serve
  curl -N --max-time 3 "http://127.0.0.1:$port/events" >"$stubs/events" 2>/dev/null &
  event_pid=$!
  sleep 0.5
  printf '# edited\n' >"$docs/README.md"
  sleep 1.5
  kill "$event_pid" 2>/dev/null || true
  run grep -c 'event: reload' "$stubs/events"
  assert_out "1"
}
