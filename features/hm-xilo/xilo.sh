#!/usr/bin/env bash
# xilo-wrapped — the real xilo CLI plus one credsctl record.
#
#   xilo-wrapped <record> -- <xilo args...>     this record's credentials
#   xilo-wrapped <xilo args...>                 the default record, XILO
#
# The record names the credential, and everything after `--` reaches the CLI untouched. The one thing
# decided here is which of the record's keys acts: a command the CLI marks as admin (cache, token,
# gc) runs as the record's XILO_ADMIN_TOKEN when it has one, since that key may not push and the
# push key cannot administer. A record without it acts as its own token — the server's 401 is the
# answer, not the wrapper's guess. A missing `--` is not guessed: the default record runs and the
# CLI is the one to reject the unknown command, rather than the wrapper silently swapping scope.
# The record's own fields win, but credsctl hands the child the caller's environment too, so an
# inherited XILO_ADMIN_TOKEN counts as the record's: a stale export is the caller's own doing.
#
# Resolving a name to a record is credsctl's job: it owns the store location (CREDS_DIR,
# CREDENTIALS_DIRECTORY, CREDS_ROOT), so a path is never spelled here, and it reports a name it
# cannot find. One record, one decrypt. Secrets live in the CLI's environment only — never in argv,
# never on stdout, never in your shell — and a record that cannot be read is credsctl's failure
# (2 with no such record, 3 for one it cannot decrypt): running xilo on a credential that is not
# live is worse than failing. Plain `xilo` beside this is the unmodified CLI, for `xilo login` and
# the rest of upstream's surface.
set -uo pipefail

# XILO_PROGRAM stands in for the store path in tests; the packaged wrapper has it baked in.
real="${XILO_PROGRAM:-__XILO_PROGRAM__}"

record=XILO
[[ ${1-} == -- ]] && shift
[[ ${2-} == -- ]] && {
  record="$1"
  shift 2
}

# Without it a record could not be named at all, and `command not found` would not say that.
if ! command -v credsctl >/dev/null 2>&1; then
  echo 'xilo-wrapped: no credsctl on PATH — hm-creds ships it, and it owns the credential store' >&2
  exit 1
fi

# The swap runs in the child, where the record's fields are. The quotes below are the child's to
# expand, not this shell's.
# shellcheck disable=SC2016
swap_admin='if [ -n "${XILO_ADMIN_TOKEN:-}" ]; then export XILO_TOKEN=$XILO_ADMIN_TOKEN; fi; exec "$@"'

# The CLI's own help marks its admin surface: these commands take `--token`, an admin token. The
# rule reads argv[1] and nothing ahead of it. shortcut: a global flag first (`--config f cache info`)
# is not seen and the swap is skipped; upgrade only if a custom config is ever run that way.
cmd=("$real" "$@")
[[ ${1-} =~ ^(cache|token|gc)$ ]] && cmd=(sh -c "$swap_admin" xilo "$real" "$@")

exec credsctl decrypt --env "$record" -- "${cmd[@]}"
