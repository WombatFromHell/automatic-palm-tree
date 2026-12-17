# Setting up a Strata model on this host

A model is a run-config fragment at `~/.config/strata/<model>.json`, read by
`strata-server@<model>.service`. `strata-server.sh` rewrites only `exe` and a `data/…` path (store
paths); everything else is passed to the CLI verbatim. Relative paths resolve against
`features.strata.dataDir` (`/var/mnt/data0/strata`).

Editing a fragment while a model is serving is safe unless it changes the model's _name_
(add/remove/rename): the router fragment is only rewritten on a name-list change, and any rewrite
reloads llama-swap, which stops the serving model. Sampling, `--max-context` and other `args` edits
leave the running model alone (the router's advertised context self-heals on the next name-list
change).

## The layout this host uses

Support files live **beside the model files**, in `models/<model>/`:

```
models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/
  Qwen4-35B-A3B-GSQ-RCO-Q4_K_S-00001-of-00002.gguf     shard 1
  Qwen4-…-00002-of-00002.gguf → ../Qwen4-35B-A3B-ngram-Q8_0.gguf_file   shard 2, one copy for every build
  trunk40-GSQ-RCO-Q4_K_S.gguf                          the engine's laid view (+ its .prepared.json stamp)
  Qwen4-…-Q4_K_S.pack/                                 experts.bin, index.txt, tokenizer/
  mtp-rt-blk40/                                        the draft layer's runtime
  expert-profile-40x256.bin → ../Qwen4-35B-A3B-GSQ-RCO-GGUF/expert-profile-40x256.bin
```

Files more than one build shares (the Q8_0 word table, the expert profile, the picture reader) stay
once under `models/` and are symlinked into the build folder, so the folder reads complete and the
bytes are not duplicated. The one exception is a repo-tracked profile: Flash-Next uses
`data/expert-profile.bin`, a store path the wrapper rewrites.

## Adopt a folder you already have

```sh
# Qwen4-35B-A3B, GSQ-RCO IQ3_XXS
python <checkout>/terminal/setup.py --family qwen4-35b-a3b --model GSQ-RCO-IQ3_XXS --yes --no-start \
  --gguf-dir <dir> --gguf-file shard1=<dir>/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  --gguf-file shard2=<dir>/Qwen4-35B-A3B-ngram-Q8_0.gguf_file \
  --prepared-beside-files --custom-label qwen4-gsq-iq3xxs

# Qwen4-35B-A3B, GSQ-RCO Q4_K_S — adopted here on 2026-12-16
env STRATA_UV=1 sh setup.sh --family qwen4-35b-a3b --model GSQ-RCO-Q4_K_S --yes --no-start --setup \
  --data-dir /var/mnt/data0/strata --gguf-dir <dir> \
  --gguf-file shard1=<dir>/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S-00001-of-00002.gguf \
  --gguf-file shard2=<dir>/Qwen4-35B-A3B-ngram-Q8_0.gguf_file \
  --prepared-beside-files --custom-label qwen4-q4k-s

# Qwen3.8-Flash-Next, GSQ-RCO IQ3_XXS
python <checkout>/terminal/setup.py --family qwen --model IQ3_XXS --yes --no-start \
  --gguf-dir <dir> --prepared-beside-files --custom-label flashnext-iq3xxs
```

`<dir>` is `models/<model>`; `--gguf-file ROLE=PATH` (`shard1`, `shard2`, `mmproj`, `mtp`) is for
files carrying their own names, never copied or renamed. `--no-start` installs and stops; `--check`
is the hardware check alone.

Run it through a Python that has pip: `env STRATA_UV=1 sh setup.sh <flags>` makes `terminal/.venv`
with uv's own Python. The Nix store Python has no pip, so `setup.py` on it stops at Step 3
(`No module named pip`) after the engine step.

Setup builds, in order: the trunk view (`qwen4_split_gguf.py`, Qwen4 only) → the pack
(`iq_pack.py --compat-bf16` for Qwen4) → the drafter runtime (`qwen4_mtp_rt.py --experts native`,
from `blk.40`) → the tokenizer (inside the pack) → the config, with a stamp beside each file.
The laid view is named `trunk40-<build>.gguf` beside the shards (`qwen4_family.gguf_trunk_view`).

**The pack is the one thing setup does not put beside the files**: it writes
`packs/<run-tag>/` (`setup.py:13012`), and `--prepared-beside-files` only moves the trunk view, the
word table and the drafter runtime (`qwen4_prepared_folder`, `setup.py:12075`). To keep it beside
the model, build it there: `--prepare-pack <dir>/<name>.pack --gguf-dir <dir>`. A rerun without that
flag builds a fresh pack in `packs/` and leaves yours alone.

## Fragments that work today

`exe` must be a bare variant name — `strata` for Flash-Next, `strata-qwen4` for Qwen4-35B-A3B. A
fragment holding Strata's own `exe: "component:strata-q4-lite"` fails: the wrapper looks for a binary
of that name beside the engine, and there is none.

`~/.config/strata/qwen4-q4k-s.json` (GSQ-RCO Q4_K_S, engine 0.1.83):

```json
{
  "cwd": ".",
  "backend": "hip",
  "gpu": [0],
  "port": 9933,
  "exe": "strata-qwen4",
  "tokenizer": "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S.pack/tokenizer",
  "args": [
    "--pack",
    "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S.pack",
    "--native",
    "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/trunk40-GSQ-RCO-Q4_K_S.gguf",
    "--native-dense-gguf",
    "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/trunk40-GSQ-RCO-Q4_K_S.gguf",
    "--ple-gguf",
    "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/Qwen4-…-00002-of-00002.gguf",
    "--expert-profile",
    "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/expert-profile-40x256.bin",
    "--expert-cache",
    "auto",
    "--kv",
    "int8",
    "--kv-resident",
    "32768",
    "--prefill",
    "4096",
    "--spec",
    "2",
    "--vram-reserve-mib",
    "512",
    "--max-context",
    "131072"
  ],
  "env": { "STRATA_HIP_WMMA": "0" },
  "qwen4_mtp": "models/Qwen4-35B-A3B-GSQ-RCO-Q4_K_S/mtp-rt-blk40",
  "qwen4_mtp_mode": "auto",
  "qwen4_mtp_spec": 3,
  "qwen4_ple": "default",
  "sampling": {
    "temperature": 0.8,
    "top_p": 0.95,
    "top_k": 20,
    "min_p": 0.01,
    "presence_penalty": 1.5
  }
}
```

It also carries `own_gguf_dir` and `own_gguf_files` (`shard1`, `shard2`), so Control keeps the role
map of the folder. The fragment omits setup's `--vision` and `vision` block: the flake engine ships
no `strata-vision`.

Paths are absolute on disk (`/var/mnt/data0/strata/…`); the `models/…` spelling above is the same
file relative to `dataDir`. `STRATA_HIP_WMMA=0` is measured, not cosmetic: with WMMA on,
Qwen4-35B-A3B returns non-finite logits past about 63 tokens. This build is measured by setup at
**about 33 GiB** of VRAM + RAM together, so on 15.9 GB VRAM and 30 GB RAM it runs slowly.

`~/.config/strata/qwen3-fn-gguf.json` (Flash-Next, Gyro S — no trunk view, PLE is the model file):

```json
{
  "cwd": ".",
  "backend": "hip",
  "gpu": [0],
  "port": 9933,
  "exe": "strata",
  "tokenizer": "/var/mnt/data0/strata/Strata-data/packs/gyro-gyro-s/tokenizer",
  "args": [
    "--pack",
    "/var/mnt/data0/strata/Strata-data/packs/gyro-gyro-s",
    "--native",
    "/var/mnt/data0/strata/models/gyro-Gyro-S/Qwen3.8-Flash-Next-Gyro-S-TQ1_0.gguf",
    "--ple-gguf",
    "/var/mnt/data0/strata/models/gyro-Gyro-S/Qwen3.8-Flash-Next-Gyro-S-TQ1_0.gguf",
    "--expert-profile",
    "data/expert-profile.bin",
    "--expert-cache",
    "auto",
    "--prefill",
    "auto",
    "--spec",
    "4",
    "--spec-min-p",
    "0.5",
    "--mtp",
    "/var/mnt/data0/strata/Strata-data/mtp/rt",
    "--kv",
    "k8v4",
    "--resident-budget-gib",
    "16",
    "--kv-resident",
    "32768",
    "--max-context",
    "131072"
  ],
  "env": { "STRATA_RESIDENT_PIN": "0" },
  "sampling": { "temperature": 1.0, "top_p": 0.95, "top_k": 20, "min_p": 0.0 }
}
```

Vision is off in the qwen4 fragments: the flake engine ships only `strata` and `strata-qwen4`, no
`strata-vision`, so pictures need the Terminal's component engine.

## Start and check

```sh
systemctl --user start strata-server@qwen4-q4k-s.service      # <name> = the fragment's name
python <checkout>/terminal/setup.py --check                   # cards, RAM, disk
python <checkout>/terminal/tools/qwen4_intake.py <dir>        # verdict: A runs now, B needs a re-layout, C lists blockers
```

The report is written beside the files it scanned (`<folder>/qwen4_intake.json`), not in the checkout;
`--out FILE` overrides it. It is the machine-readable verdict `tools/packaging/make_model_release.py
--intake` reads to plan a model release.

The unit cds to `dataDir` and sets `LimitMEMLOCK=infinity` (a pinned pack that fails to lock falls
back to CPU weights). It ships only with `features.strata.router.enable`; `strata-setup` is always
installed. A stamp (`<file>.prepared.json`, `<pack>/.strata-prepared.json`) travels with the file, so
a folder you move or rename is not rebuilt — the stamps are keyed by size and digest, not by path.

## Not available

- `strata models import <dir> --plan` is preview-only: it never writes, and rejects a folder holding
  more than one model or a variant it does not recognise. Use `setup.py` for files on disk.
- `tools/qwen4_to_flashnext_gguf.py` does not exist. A raw Qwen4 GGUF (case A) is re-laid by
  `iq_pack.py --compat-bf16`, which `strata-setup --yes` passes for `qwen4`.
- `strata profile validate` / `components verify` check a saved profile, so make one first:
  `strata profile create <name> --from-config ~/.config/strata/<model>.json`.
