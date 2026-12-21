#!/usr/bin/env bats
# features/hm-xilo/xilo.sh against PATH stubs: argv and environment only.
#
# Contract under test: `xilo-wrapped [<record> --] <xilo args...>`. The record names the credential,
# and everything after `--` reaches the real CLI verbatim; with no record named the default is `XILO`.
# Which record a bare name means is credsctl's business — it resolves `XILO` to `XILO.sops.yaml` and
# reports a name it cannot find — so the wrapper resolves nothing and asks for exactly one record in
# one decrypt. A record that cannot be read is credsctl's failure and stops the run rather than
# running the CLI on a stale credential; without credsctl on PATH the wrapper says where credentials
# come from instead of failing with `command not found`. Secrets never reach stdout or the caller's
# environment: credsctl execs the CLI with them in its environment only.
#
# XILO_PROGRAM stands in for the real binary so the wrapper can be run without a build.

load helpers

# The real-binary test below needs the host's own PATH (helpers' host_path): stubs must not shadow
# sops or age-keygen, and an unset host_path would leave `PATH="$real/bin:"` resolving the trailing
# entry to the cwd.
setup() {
  harness_stub_dir
  script="$repo/features/hm-xilo/xilo.sh"
  creds="$stubs/creds"
  mkdir -p "$creds"

  # Quoted heredoc: every $ below is the stub's own runtime variable, not setup's.
  stub xilo-real <<'EOF'
#!/usr/bin/env bash
log="${XILO_STUB_LOG:?}"
printf 'xilo %s\n' "$*" >> "$log"
printf 'xilo-env XILO_URL=%s XILO_TOKEN=%s XILO_CACHE=%s\n' "${XILO_URL:-none}" "${XILO_TOKEN:-none}" "${XILO_CACHE:-none}" >> "$log"
exit "${XILO_EXIT:-0}"
EOF

  # Real credsctl semantics for the one form the wrapper uses: `decrypt --env NAME -- CMD` execs CMD
  # with the record's fields in its environment. A bare name resolves the way credsctl resolves it —
  # .cred first, then a sops record of either shape — and a name carrying a suffix names that backend
  # explicitly; a record that is not there is exit 2. A sops record holds plaintext json in these
  # tests (the stub reads fields, not real sops), split on NUL so a multi-line secret survives.
  # XILO_STUB_FAIL turns the decrypt into exit 3: a record that exists but cannot be read.
  stub credsctl <<'EOF'
#!/usr/bin/env bash
log="${XILO_STUB_LOG:?}"
store="${CREDS_DIR:-$CREDENTIALS_DIRECTORY}"
printf 'credsctl %s\n' "$*" >> "$log"
[ "$1" = decrypt ] && [ "$2" = --env ] || exit 1
[ -n "${XILO_STUB_FAIL:-}" ] && exit 3
shift 2
assigns=()
while [ "${1:-}" != "--" ]; do
  name="$1"
  base="$name"
  want=""
  case "$name" in
    *.sops.json) base="${name%.sops.json}"; want="$store/$base.sops.json" ;;
    *.sops.yaml) base="${name%.sops.yaml}"; want="$store/$base.sops.yaml" ;;
  esac
  if [ -z "$want" ]; then
    want="$store/$base.cred"
    [ -e "$want" ] || want="$store/$base.sops.json"
    [ -e "$want" ] || want="$store/$base.sops.yaml"
  fi
  [ -e "$want" ] || exit 2
  case "$want" in
    *.sops.json | *.sops.yaml)
      while IFS= read -r -d '' assignment; do
        key="${assignment%%=*}"
        [ "$key" = secret ] && assignment="$base=${assignment#*=}"
        assigns+=("$assignment")
      done < <(jq -j 'to_entries[] | select(.value | type == "string" and length > 0) | "\(.key)=\(.value)\u0000"' "$want")
      ;;
    *) assigns+=("$base=$(cat "$want")") ;;
  esac
  shift
done
shift
exec env "${assigns[@]}" "${@}"
EOF
}

run_wrapper() {
  env PATH="$stubs:$PATH" CREDENTIALS_DIRECTORY="$creds" XILO_PROGRAM="$stubs/xilo-real" XILO_STUB_LOG="$calls" bash "$script" "$@"
}

# One bundle record holds every field the CLI reads, which is the shape the default record has.
bundle() {
  jq -n --arg u "${1:-https://xilo.test}" --arg c "${2:-acme/pkgs}" --arg t "${3:-secret-token}" \
    '{XILO_URL:$u,XILO_CACHE:$c,XILO_TOKEN:$t}' >"$creds/${4:-XILO}.sops.yaml"
}

# A record may hold both keys — the one it pushes as, and a manage key that may not push.
bundle_manage() {
  bundle "$@"
  local f="$creds/${4:-XILO}.sops.yaml"
  jq '. + {XILO_ADMIN_TOKEN: "manage-token"}' "$f" >"$f.tmp" && mv "$f.tmp" "$f"
}

@test "with no record named the default record XILO is the credential" {
  bundle
  run run_wrapper status
  assert_status 0
  assert_call '^credsctl decrypt --env XILO -- '
  assert_call '^xilo status$'
  assert_call '^xilo-env XILO_URL=https://xilo.test XILO_TOKEN=secret-token XILO_CACHE=acme/pkgs$'
}

@test "-- as the first argument selects the default record too" {
  bundle
  run run_wrapper -- status
  assert_status 0
  assert_call '^credsctl decrypt --env XILO -- '
  assert_call '^xilo status$'
}

@test "a record named before -- is the credential, and the args after it are verbatim" {
  bundle https://admin.test admin/pkgs manage-token XILO_NIXPKGS
  run run_wrapper XILO_NIXPKGS -- cache info default/nixpkgs
  assert_status 0
  assert_call '^credsctl decrypt --env XILO_NIXPKGS -- '
  assert_call '^xilo cache info default/nixpkgs$'
  assert_call '^xilo-env XILO_URL=https://admin.test XILO_TOKEN=manage-token XILO_CACHE=admin/pkgs$'
}

# Which identity acts is decided by the command's shape and the record's contents, not by either
# alone. The CLI marks its own admin surface — `cache`, `token` and `gc` carry `--token`, an admin
# token — while `status`/`push`/`use`/`login` act as whatever token they are given and `fsck` is
# local-only, so none of those swap.
@test "an admin-shaped command acts as the record's manage token" {
  bundle_manage https://admin.test admin/pkgs push-token XILO_NIXPKGS
  run run_wrapper XILO_NIXPKGS -- cache info default/nixpkgs
  assert_status 0
  assert_call '^xilo cache info default/nixpkgs$'
  assert_call '^xilo-env XILO_URL=https://admin.test XILO_TOKEN=manage-token XILO_CACHE=admin/pkgs$'
}

@test "cache, token and gc swap to the manage token, and only they" {
  bundle_manage
  for cmd in cache token gc; do run run_wrapper "$cmd" list; done
  for cmd in status push use login fsck; do run run_wrapper "$cmd"; done
  # Counts, not grep: `grep -q` over the whole log still passes when one extra command swaps.
  assert_calls '^xilo-env .* XILO_TOKEN=manage-token ' 3
  assert_calls '^xilo-env .* XILO_TOKEN=secret-token ' 5
}

# No manage key means the record's own token acts. The swap is an upgrade, never a failure: a call
# the push key cannot make is the server's 401 to give, not the wrapper's to guess at.
@test "an admin-shaped command on a record with no manage token acts as its own" {
  bundle https://admin.test admin/pkgs push-token XILO_NIXPKGS
  run run_wrapper XILO_NIXPKGS -- cache info default/nixpkgs
  assert_status 0
  assert_call '^xilo-env XILO_URL=https://admin.test XILO_TOKEN=push-token XILO_CACHE=admin/pkgs$'
}

# The boundary is `--`, not a guess: a record with no `--` is an argument, so the default record runs
# and the CLI is the one to reject the unknown command. Guessing here would silently swap the scope.
@test "a record with no -- is an argument, not a record" {
  bundle
  run run_wrapper XILO_NIXPKGS status
  assert_status 0
  assert_call '^credsctl decrypt --env XILO -- '
  assert_call '^xilo XILO_NIXPKGS status$'
}

@test "argv reaches the real CLI verbatim, including a path argument" {
  bundle
  run run_wrapper push --jobs 4 --dry-run ./result
  assert_status 0
  assert_call '^credsctl decrypt --env XILO -- '
  assert_call '^xilo push --jobs 4 --dry-run ./result$'
}

@test "a record credsctl cannot find stops the run" {
  run run_wrapper status
  assert_status 2
  assert_no_call '^xilo'
}

# A record that exists but cannot be decrypted must not run the CLI on a credential that is not
# live: credsctl's 3 is passed through, as hm-njust's xilo-push refuses to push to the wrong cache.
@test "a record credsctl cannot decrypt stops the run" {
  bundle
  run env PATH="$stubs:$PATH" CREDENTIALS_DIRECTORY="$creds" XILO_STUB_FAIL=1 XILO_PROGRAM="$stubs/xilo-real" XILO_STUB_LOG="$calls" bash "$script" status
  assert_status 3
  assert_no_call '^xilo'
}

@test "the CLI's exit status is the wrapper's" {
  bundle
  run env PATH="$stubs:$PATH" CREDENTIALS_DIRECTORY="$creds" XILO_PROGRAM="$stubs/xilo-real" XILO_STUB_LOG="$calls" XILO_EXIT=7 bash "$script" push acme/pkgs ./result
  assert_status 7
  assert_call '^xilo push acme/pkgs ./result$'
}

# A host that ships hm-xilo without hm-creds has a wrapper that can read nothing; `command not
# found` would not say so, so the missing script is named instead.
@test "no credsctl on PATH names where credentials come from" {
  bundle
  # /usr/bin has no credsctl (it lives in the nix profile), so this is the real fallback.
  run env PATH=/usr/bin CREDENTIALS_DIRECTORY="$creds" XILO_PROGRAM="$stubs/xilo-real" XILO_STUB_LOG="$calls" bash "$script" status
  assert_status 1
  assert_no_call credsctl
  assert_out 'hm-creds'
}

# --- real binaries: the record reaching a consumer --------------------------
#
# End to end with real sops, real age and the real credsctl, a mock age key and mock secrets. The
# record is written as plaintext and sealed in place, the route the CLI recommends. The point is the
# security properties of the hand-off, not just the values: the wrapper execs the CLI with the
# secrets in its environment only, so the plaintext never appears in the wrapper's own output, never
# in the argv the CLI is given, never as a file, and never in the caller's environment.
@test "a record reaches a real consumer through the wrapper, with no plaintext in sight" {
  PATH="$host_path" command -v sops >/dev/null 2>&1 || skip "no sops on the host PATH"
  PATH="$host_path" command -v age-keygen >/dev/null 2>&1 || skip "no age-keygen on the host PATH"
  real="$(mktemp -d)"
  mkdir -p "$real/bin"
  cp "$repo/features/hm-creds/credsctl.sh" "$real/bin/credsctl"
  chmod +x "$real/bin/credsctl"
  PATH="$host_path" age-keygen -o "$real/key" 2>/dev/null || skip "age-keygen failed"
  printf 'creation_rules:\n  - path_regex: \.sops\.(json|yaml)$\n    age: %s\n' \
    "$(grep '^# public key:' "$real/key" | awk '{print $NF}')" >"$real/.sops.yaml"

  # A literal block scalar keeps the secret's newlines exactly, which is the shape a multi-line
  # secret has to be stored in: a plain scalar would fold them into spaces.
  printf 'XILO_URL: https://xilo.test\nXILO_CACHE: acme/pkgs\nXILO_TOKEN: |-\n  tok\n  multi\n  line\n' \
    >"$real/XILO.sops.yaml"

  # The consumer reports what it saw as presence markers and a line count — never the values, so a
  # grep for a secret anywhere in the wrapper's output is a real leak test. The markers are named
  # `secret`, not `token`: the leak grep below looks for `tok`, and a `token-set` marker would
  # match it and make the test unsatisfiable.
  cat >"$real/consumer" <<'EOF'
#!/usr/bin/env bash
printf 'consumer argc=%s url-set=%s secret-set=%s cache-set=%s\n' "$#" \
  "${XILO_URL:+set}" "${XILO_TOKEN:+set}" "${XILO_CACHE:+set}"
printf 'consumer secret lines=%s\n' "$(printf '%s\n' "${XILO_TOKEN:-}" | wc -l)"
EOF
  chmod +x "$real/consumer"

  env PATH="$real/bin:$host_path" CREDS_DIR="$real" SOPS_AGE_FILE="$real/key" \
    bash "$repo/features/hm-creds/credsctl.sh" encrypt "$real/XILO.sops.yaml"
  before=$(sha256sum "$real/XILO.sops.yaml")

  # Command substitution leaves no `$status`, so the child's exit code is taken from `$?` here —
  # otherwise this test would assert nothing once it stops skipping.
  out=$(env PATH="$real/bin:$host_path" CREDENTIALS_DIRECTORY="$real" SOPS_AGE_FILE="$real/key" \
    XILO_PROGRAM="$real/consumer" bash "$script" XILO -- push acme/pkgs ./result 2>&1)
  status=$?
  [ "$status" -eq 0 ]
  grep -q 'consumer argc=3 url-set=set secret-set=set cache-set=set' <<<"$out"
  # Three lines is the multi-line value arriving whole as one variable, not split into two.
  grep -q 'consumer secret lines=3' <<<"$out"

  # No secret reaches the wrapper's output, the record is byte-identical, and no decrypted file is
  # written beside it — the plaintext only ever lives in the child's environment.
  run ! grep -q -e 'xilo.test' -e 'acme/pkgs' -e 'multi' -e 'tok' <<<"$out"
  [ "$before" = "$(sha256sum "$real/XILO.sops.yaml")" ]
  # LC_ALL=C so the record sorts first; the host's UTF-8 collation folds case and would not.
  [ "$(find "$real" -type f -not -path "$real/bin/*" | LC_ALL=C sort | tr '\n' ' ')" = \
    "$real/.sops.yaml $real/XILO.sops.yaml $real/consumer $real/key " ]
  rm -rf "$real"
}
