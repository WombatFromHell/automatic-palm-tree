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

Pack paths absolutely, and a raw `.gguf` is not loadable as `model:` — pack it with `pack-gguf`
(below). `max-model-len` is the only per-model key the writer copies into the fragment; anything else
llama-swap needs goes under the document's own `capabilities:` block.

## Pack a GGUF

Needs `features.radiance.with-gguf.enable`, which is what puts the plugins — and the packer — on
PATH:

```bash
pack-gguf /var/mnt/data0/models/foo-IQ4_XS.gguf /var/mnt/data0/models/foo.rad
```

It writes the container beside a scratch skeleton it removes on exit, so the output directory needs
room for roughly the model's size twice over. The first thing it runs is rad-convert's plan gate, so
an unsupported family, a weight type no kernel serves, or a shape that does not divide fails in about
a second with rad-convert's own message and writes nothing. Anything after the output path reaches
rad-convert unchanged, which is the escape hatch when the gate names a weight to requantise:
`pack-gguf foo.gguf --quant 'output.weight=rtn:codes=i8,group=128'`.

The plugin home baked into the script is the one this generation built, so the container's declares match
the server that will load it. The packer checks that before touching a model: it loads the home against the
engine it is about to run (`rad-convert --list-quantizers`), and an ABI mismatch is a refusal at load, not a
55 GiB container that will not serve. With `--mtp-gguf` it also requires the loaded `ggufimport` to take a
`head` option, which is what the head's rules need. Rebuild the feature after bumping the
`gguf-on-radiance` pin, or the packer keeps using the old plugins and refuses the head.

## Start and check

```bash
systemctl --user start radiance-server@<name>.service   # or just call the router: it starts it
curl -s http://127.0.0.1:9935/health
```

With `features.radiance.router.enable`, llama-swap owns loading and unloading instead: the fragment
`~/.config/llama-swap/radiance.yaml` names `<name>` with `cmd = radiance-router-keep <name>`,
`proxy = http://host:port` from that document, and `ttl` (default 300s) after which the router stops
the unit. A capabilities-only edit never rewrites the fragment, so a served model is not reloaded by
an unrelated change.

## Not available here

- ffmpeg is off (`-DRAD_WITH_FFMPEG=OFF`), so no media/vision decoding.
- One GPU interface: `features.radiance.gpuTargets = ["gfx1201"]` (the RX 9070 XT). Name more only
  when the box carries another card.
- No python tooling (`rad-export`, spec-gen) and no test suite in the closure; the pin's tree is used
  raw, so a repo-side fix goes through `tack patch add radiance <file>`.
