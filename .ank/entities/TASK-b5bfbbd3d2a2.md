---
id: TASK-b5bfbbd3d2a2
type: task
slug: xilo-push-resolves-a-generation-and-is-the-only
title: xilo-push resolves a generation and is the only push recipe
created: 2026-12-01T19:32:29Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-njust/nix.just
  - tests/njust.bats
  - tests/suite-ledger.txt
blocked_by: []
done_criteria: |
  njust xilo-push is the one recipe that uploads a closure to the xilo cache: bare xilo-push pushes the scope's currently active generation resolved from its profile, xilo-push hm 300 pushes the generation id list-hm or list-os prints, and xilo-push <path> pushes a closure or out-link you name. A generation id that is not in that profile exits non-zero naming the id, a scope with no system profile on this host exits non-zero and points at hm, --dry-run previews the resolved closure and pushes nothing, and any other flag is refused. XILO_CACHE still names the cache and hm-xilo's wrapper still supplies URL and TOKEN. hm-push, os-push, hm-push-active, os-push-active and _deploy's --with-xilo all push through xilo-push, and the tests that drove _push drive xilo-push instead. Asserted in tests/njust.bats against the PATH stubs, that suite's floor is raised in tests/suite-ledger.txt, and bash tests/run.sh is green.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/4d676facf8cb@79e1542
    tree: scope/2e54936d32c8
    criteria: aca84ddbe6d8
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 5
---

`_push` already resolves a closure and pushes it, and `_deploy` mode `push` hands it a profile
symlink. What is missing is a way to push a generation that is not the active one: `list-hm`
and `list-os` print ids and store paths, and neither is accepted today.

A generation id needs no parsing of that output. Nix's profile mechanism leaves the generation
as its own symlink beside the profile, measured here:
`~/.local/state/nix/profiles/home-manager-300-link -> /nix/store/…-home-manager-generation`,
and `/nix/var/nix/profiles/system-<id>-link` for a system profile. `_resolve` already walks
link -> store path, so an id, a profile and a bare store path are the same call: id resolves to
`<profile>-<id>-link`, everything else goes to `_resolve` unchanged. Scope says only where the
default profile lives.

Centralising it means `_deploy` stops carrying its own push call: mode `push` and `--with-xilo`
call `xilo-push`, and `hm-push`/`os-push`/`hm-push-active`/`os-push-active` reach the cache
through that one recipe. The five tests that drive `_push` directly become `xilo-push`.
