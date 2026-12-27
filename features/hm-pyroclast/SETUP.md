# SETUP

## Pyroclast: the qwen4-3bit model pack

Per the upstream MODELS.md (Qwen4 section), the 3-bit pack is the `UD-Q3_K_XL/*`
folder plus `mmproj-BF16.gguf` one level up — the picture reader sits beside the
pack directory and pyroclast's eyes_file finds it there. About 28.8 GiB on disk.

```sh
hf download unsloth/Qwen4-35B-A3B-GGUF --include "UD-Q3_K_XL/*" --local-dir /var/mnt/data0/models/Qwen4-35B-A3B-GGUF
hf download unsloth/Qwen4-35B-A3B-GGUF mmproj-BF16.gguf --local-dir /var/mnt/data0/models/Qwen4-35B-A3B-GGUF
```

Then register the pack as a userspace config document -- one YAML or JSON file per routed model in
`~/.config/pyroclast/`, named after the llama-swap id (the fragment writer scans the dir; YAML is first-class, JSON a backup):

```json
{ "model": "/var/mnt/data0/models/Qwen4-35B-A3B-GGUF/UD-Q3_K_XL", "port": 9934 }
```

`model` is required (a GGUF pack dir or a single `.gguf` file); `port` is optional and defaults to
`features.pyroclast.serverPort` (9934). The file `<name>.yaml` becomes model `<name>` in
`~/.config/llama-swap/pyroclast.yaml`, served by `pyroclast-server@<name>`; adding or editing a
file refreshes the fragment (a watcher runs the writer), removing it unrouts the model.

Engine flags that are not per-model -- sampling defaults (`--temp`, `--top-k`, `--top-p`),
`--kv`, `--reserve`, ... -- go in `features.pyroclast.extraServeArgs` on the
host. Per-request sampling (temperature, top_k, ...) travels in the request body, as always.

The router advertises `capabilities.context` from the last positive integer space-separated
`--ctx-size`/`--ctx` value in document `serveArgs` plus `extraServeArgs`; missing or invalid
values omit it.
