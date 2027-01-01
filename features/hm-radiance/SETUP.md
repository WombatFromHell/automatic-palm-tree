# Setting up a radiance model on this host

radiance serves one config document per process: `~/.config/radiance/<name>.yaml`, and the unit that
serves it is `radiance-server@<name>.service`. Nothing here is generated for you -- drop a YAML file in
that directory and, when routed, the writer adds its router entry on the next refresh.

## Add a model

`~/.config/radiance/<name>.yaml`, radiance's own shape (validate with `radiance --config <file>`):

```yaml
server:
  host: 127.0.0.1
  port: 9935 # one port per name: the fragment's proxy is read from here
models:
  <name>:
    model: /var/mnt/data1/models/foo.rad # .rad container, HF checkpoint dir, or HF repo id
    max-model-len: 32768 # becomes llama-swap's static context capability
```

Pack paths absolutely, and a raw `.gguf` is not loadable as `model:` — convert it with `rad-convert`
(below). `max-model-len` is the only per-model key the writer copies into the fragment; anything else
llama-swap needs goes under the document's own `capabilities:` block.

## Pack a GGUF

## Pack a GGUF

`rad-convert` ships in the engine closure (`bin/rad-convert`, with the recipes
in `share/radiance/recipes`), so a GGUF converts directly -- no out-of-tree
plugins. The qwen4-35b-a3b pair:

```bash
rad-convert MODEL-00001-of-00002.gguf -o OUT.rad \
  --set quantization_config.quant_method= --max-ctx 262144 \
  --draft-model DRAFTER_DIR \
  --recipe "$(dirname "$(command -v rad-convert)")/../share/radiance/recipes/qwen4-35b-a3b-df2.recipe" \
  --recipe "$(dirname "$(command -v rad-convert)")/../share/radiance/recipes/qwen4-35b-a3b-gguf.recipe"
```

The `--set` clears the GGUF's `file_type` descriptor (an unclaimed
`gguf_ftype_26` otherwise refuses the run); df2 first so its rules decide the
drafter's weights and the gguf recipe decides everything else. The multi-shard
split (including the ple n-gram table shard) is read as one checkpoint from the
first shard. `--draft-model` takes a safetensors drafter dir (BF16, not a
quantised GGUF drafter). Rebuild the feature after bumping the `radiance` pin,
so the recipes and the engine move together.

## Start and check

```bash
systemctl --user start radiance-server@<name>.service   # or just call the router: it starts it
curl -s http://127.0.0.1:9935/health
```

With routing on (the default; set `features.radiance.router.enable = false` to opt out), llama-swap owns loading and unloading instead: the fragment
`~/.config/llama-swap/radiance.yaml` names `<name>` with `cmd = radiance-router-keep <name>`,
`proxy = http://host:port` from that document, and `ttl` (default 300s) after which the router stops
the unit. A capabilities-only edit never rewrites the fragment, so a served model is not reloaded by
an unrelated change.

## Not available here

- ffmpeg is libav-only: `-DRAD_WITH_FFMPEG=ON` against a trimmed `pkgs.unstable`
  ffmpeg-headless (the five libav libs, no CLI binaries, no external encoders), so media/vision
  decoding works but the H.264 round-trip (video-restoration clips) is unavailable.
- One GPU interface: `features.radiance.gpuTargets = ["gfx1201"]` (the RX 9070 XT). Name more only
  when the box carries another card.
- No python tooling (`rad-export`, spec-gen) and no test suite in the closure; the pin's tree is used
  raw, so a repo-side fix goes through `tack patch add radiance <file>`.
