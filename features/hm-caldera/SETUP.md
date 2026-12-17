# Setting up a Qwen4 model with hm-caldera on this host

A model is a run-config fragment at `~/.config/caldera/<name>.json` (XDG config home), in caldera's
own v2 JSON shape, passed to the engine **verbatim** — there is no rewriter. Start it with
`systemctl --user start caldera-server@<name>.service`; the server binds 127.0.0.1:9934
(`features.caldera.serverPort`). Relative paths inside a fragment resolve against the fragment's own
directory, so name packs absolutely.

With `features.caldera.router.enable` (on for methyl-bazzite), llama-swap fronts the unit: every
fragment in `~/.config/caldera`, plus the ones this feature ships via `features.caldera.runConfigs`,
becomes a llama-swap model that loads on request and unloads after `router.ttl` seconds idle. The
router reads each fragment's own `max-context` as its context capability — no flag lists to keep in
sync.

What ships, from one pin (`.tack/pins.toml`: `caldera`, frozen — a bare `tack update` never moves
it; bump by hand with `tack update caldera`):

- `caldera` — the engine built from source against TheRock 10.2 for gfx1201 (the RX 9070 XT), with
  `-DBASALT_MODELS=qwen4exp`: this feature serves Qwen4 and nothing else, because this box has no
  other `.basalt` pack family. It carries caldera's `serve/` server and the expert profiles from
  `data/profiles/` (the engine picks the right one for a model; the config format has no profile
  key). The `caldera-serve` shim runs `serve/` on a nix Python.

## Fragment for the STQ pack already on this box

`/var/mnt/data0/strata/models/Qwen4-35B-A3B-STQ-3bpw/Qwen4-35B-A3B-STQ-3.000bpw-16GB.basalt` is the
configuration upstream benchmarks on an RX 9070 XT (15.5 GiB VRAM, no expert-streaming thrash):

```json
{
  "version": 2,
  "models": [
    {
      "model": "/var/mnt/data0/strata/models/Qwen4-35B-A3B-STQ-3bpw/Qwen4-35B-A3B-STQ-3.000bpw-16GB.basalt",
      "alias": "qwen4-stq",
      "gpu": "0",
      "kv": "nvfp4",
      "max-context": 262144
    }
  ]
}
```

Save it as `~/.config/caldera/qwen4-stq.json`, then:

```sh
systemctl --user start caldera-server@qwen4-stq.service
curl -s http://127.0.0.1:9934/health          # the unit itself, before llama-swap sees it
```

After a `home-manager` switch, ask the router for a completion and watch the unit start on demand;
sanity-check VRAM against upstream's table (README.md, "Qwen4-35B-A3B STQ 3-bit" rows) — a result
far off it is odd, report it with its suspected cause.

Editing a fragment while a model is serving is safe unless it changes the model's _name_
(add/remove/rename): the router fragment is only rewritten on a name-list change, and any rewrite
reloads llama-swap, which stops the serving model. Sampling, reasoning and `max-context` edits leave
the running model alone (the router's advertised context self-heals on the next name-list change).
A model you have **not** given a fragment gets the document this feature ships in the store: set
`features.caldera.runConfigs.<name>` to a whole v2 document (same shape as above). It is routed and
served exactly like a userspace fragment; the server's only runtime write is the totals file, which
`server.totals-file` keeps out of `~/.config/caldera` (here: `~/.cache/basalt/<name>.totals.json`).
