# hm-valinor: Valinor inference engine feature module

## What this is

A prebuilt llama.cpp-based inference engine with HIP GPU support, shipped as a release asset
(tar.gz + published .sha256) from github:chaples55/valinor-llm, tag v1.1.10, frozen via .tack.

The module follows the hm-strata/hm-pyroclast pattern: one model per routed document
(`~/.config/valinor/<name>.yaml`; `.json` is a backup), a systemd unit per document, and llama-swap router support
behind `features.valinor.router.enable` (on by default; set false to opt out).

## Pin requirements

Two pins in `.tack/pins.toml`, both resolved at v1.1.10. Like every release-asset pin they carry
no `frozen` field -- that names a fetch pin's git rev; the lock's version and sha256 are the freeze.

- `valinor`: the release asset `valinor-linux-x64-hip.tar.gz`
- `valinor-checksum`: the published `.sha256` file beside it

Update with `tack update valinor valinor-checksum` (they move together). To bump to a new
release, edit the url templates to the new tag and update.

## Document contract

Each routed model is a YAML or JSON document under `~/.config/valinor/` (JSON is a YAML subset):

```json
{
  "model": "/path/to/model.gguf",
  "port": 9938,
  "serveArgs": ["--ctx-size", "4096", "--flash-attn"]
}
```

- `model` (required): absolute path to the GGUF file.
- `port` (optional): the port the server listens on; defaults to `features.valinor.serverPort`
  (9938). The router's fragment proxies to the same port.
- `serveArgs` (optional): array of strings, appended verbatim to the server command.
- A `serveArgs` entry may reference engine-bundled data as `engine:<path-under-engine-dir>`,
  resolved at run time against the engine's own directory (the dir of the unit's `VALINOR_BIN`),
  so a doc never pins a store path that moves with every release -- e.g.
  `"--spec-draft-vocab", "engine:data/draft-vocab/en-fr.bin"` for a Qwen4 model's DFlash2 draft
  vocab. Models whose draft is not Qwen-tokenizer-based (e.g. nemochonk) do not use it: omit.
- `contextWindow` (optional): positive integer overriding the context window the router
  advertises; when absent, the last positive integer space-separated
  `-c`/`--ctx-size`/`--ctx` value in `serveArgs` plus `features.valinor.extraServeArgs`.
  Missing or invalid values omit the context capability and metadata.
- `maxTokens` (optional): positive integer maximum output tokens. When absent, the router uses
  `features.valinor.maxTokens` if set, otherwise 25% of the resolved context window (floored,
  minimum 1). The router emits it as `metadata.max_tokens` (informational) and
  `filters.setParams.max_tokens` (enforced by llama-swap) whenever known.
- The router emits `capabilities.context` and `metadata.context_window` from the resolved
  context window; both are omitted when none is known.
- `env` (optional): object of environment entries exported into the served process -- runtime
  knobs that are env, not argv, e.g. `"GGML_CUDA_MOE_ARENA_MARGIN_MB": "8192"` (upstream's
  autopilot keeps user-set values instead of recomputing them).

The file stem (`<name>` in `<name>.yaml`) is the llama-swap id, the systemd unit instance, and
the proxy name.

## Runtime

The package patches every ELF's RUNPATH so the bundled libraries and TheRock's ROCm 10.2.0
runtime (libhipblas, librocblas, libamdhip64, libomp) resolve with no LD_LIBRARY_PATH at run
time. The unit also carries VALINOR_RPATH as a belt-and-suspenders fallback.

## Router support

With `hm-llamaswap` in the host's feature list (`features.valinor.router.enable` defaults on; set it to false to opt out):

- A fragment writer renders `~/.config/valinor/*.yaml` and `*.json` into the llama-swap store as
  idiomatic YAML. A stem present as both is rejected; a document with no usable `model` is logged
  and skipped.
- A path unit watches the config dir and re-runs the writer when documents change.
- Each document gets a `valinor-server@<name>.service` unit, started and stopped by llama-swap.
- The keeper (`valinor-router-keep`) holds llama-swap's process open for the unit's lifetime.

## Files

- `home.nix`: options (gpuTargets, serverPort, extraServeArgs, maxTokens, router.enable, router.ttl).
- `_package.nix`: the engine derivation (checksum verify, unpack, patchelf RUNPATH, loader-trace
  install check).
- `_server.nix`: the wrapper call (`valinor-server`, built by `lib/inference-router.nix#mkDocServer`)
  and the systemd unit.
- `_router.nix`: the fragment writer, keeper, watcher, and router assertion.
- `verify.sh`: the checksum proof, run inside the derivation.
- `SETUP.md`: this file.
