# Setting up a PolyStrata model on this host

A model is a run-config fragment at `~/.config/polystrata/<model>.json`, read by
`polystrata-server@<model>.service`. The directory is deliberately **not** the Strata project's
`~/.config/strata`, so this feature and `hm-strata` coexist without touching each other.
`polystrata-server.sh` rewrites only `exe` and a `data/…` path (store paths); everything else goes
to the Terminal verbatim. Relative paths resolve against `features.polystrata.dataDir`
(`~/.local/share/polystrata`, which the wrapper creates on first start).

What ships, from two pins that are bumped by hand together (see `.tack/pins.toml`):

- `polystrata-engine` — the prebuilt release asset `v0.2.20-poly.15/strata-poly-linux-x64-hip-rdna4`.
  One `strata-poly` binary for the RDNA4 family (gfx1200 + gfx1201), engine 0.1.66, with its ROCm
  10.2 runtime (`rocm/lib`), the hipBLASLt tuning table for gfx1201 and one expert profile
  (`profiles/qwen4exp-40x256.prof`) extracted beside it in the store. Nothing compiles; there is no
  `gpuTargets` option because the asset fixes the card family. Vision is **none** in this build.
- `polystrata-terminal` — the repo at the release's own tag (`v0.2.20-poly.15`, commit d729601e,
  the same rev BUILD.json inside the asset names), used only for `terminal/` and `tools/`, run on a
  nix Python. The shim `polystrata-cli` is one exec of `terminal/serve/server.py`.

## Fragments

The fragment holds the engine's own config keys. Omit `exe`: the wrapper always points it at the
store's `strata-poly`, and a bare variant name would look for a binary beside the engine that this
asset does not ship. `tokenizer` is required — the store ships no default.

```json
{
  "cwd": ".",
  "backend": "hip",
  "gpu": [0],
  "tokenizer": "models/Qwen4-Exp-40B-A3B/tokenizer",
  "args": [
    "--model",
    "models/Qwen4-Exp-40B-A3B/Qwen4-Exp-40B-A3B-00001-of-00002.gguf",
    "--shard",
    "models/Qwen4-Exp-40B-A3B/Qwen4-Exp-40B-A3B-00002-of-00002.gguf",
    "--expert-profile",
    "models/Qwen4-Exp-40B-A3B/qwen4exp-40x256.prof",
    "--max-context",
    "32768"
  ],
  "env": {},
  "sampling": { "temperature": 0.7, "top_p": 0.8 }
}
```

The example is a starting point, not a measured build: `strata-poly --help` runs without a GPU and
is the source of truth for flags (`--model`, `--shard`, `--expert-profile`, `--window`,
`--draft-model`, the `--kv-*` family). The asset's own profile is at `<store>/bin/profiles/` —
either name it absolutely, or copy it into the data root as above; a tuned copy in the data root
wins, because the wrapper rewrites only paths the data root does **not** hold.

A path in `args` starting with `data/` or `terminal/data/` is rewritten into the tree beside the
engine (`$out/share/polystrata/terminal/…`) unless the data root holds that file itself. Model files, packs and
profiles live under the data root; keep them there and spelling them relative to it is all a
fragment needs.

## Start and check

```sh
systemctl --user start polystrata-server@qwen4exp.service   # <name> = the fragment's name
curl -s http://127.0.0.1:9933/v1/models                      # backend port, clients never see it
```

With `features.polystrata.router.enable` (and `hm-llamaswap` in the host list) the router fronts
`:9933`: a request to the router loads the model on demand and unloads it after
`router.ttl` seconds idle (default 300), which stops the unit and frees VRAM. A new fragment under
`~/.config/polystrata/` is picked up without a rebuild — the path unit regenerates the router's
`polystrata.yaml` fragment. A hung engine is recovered with
`systemctl --user restart polystrata-server@<model>.service`.

The unit cds to `dataDir`, creating it when missing, and sets
`LimitMEMLOCK=infinity` (a resident pin that fails to lock falls back to CPU weights). It ships
only with the router enabled; the engine package itself is always on `home.packages`.

## Model files

Put GGUFs, tokenizers and profiles under `~/.local/share/polystrata/` — the data root is the cwd a
fragment's relative paths resolve against. PolyStrata's own setup flow (`terminal/setup.py`, run
from the pinned tree or a checkout) can lay out a model folder; this feature does not run it, and
setup never writes outside the data root you point it at.

## Bumping the pins

Both pins move by hand, together — `tack update` alone cannot discover the asset (its name carries
the release's src hash, which no tag derives):

1. Pick the new PolyStrata release; note its asset URL and the tag.
2. Replace `polystrata-engine`'s url in `.tack/pins.toml`, run `tack update polystrata-engine`.
3. Point `polystrata-terminal` at the same tag, `tack update polystrata-terminal`; check the asset's
   BUILD.json `commit` equals the terminal pin's rev — that equality is what keeps engine and
   Terminal in lockstep.

## Not checked here

No GPU inference has run on this box. What is proven, on every build: the asset's loader resolves
under nix (installCheck runs `strata-poly --help` and requires its usage line), the bundled ROCm
libs, tuning table, profile and BUILD.json are present, and the Terminal's imports resolve on the
baked interpreter. The eval-tier suite (`tests/polystrata.nix`, 13 attrs) proves what the options
become — units, fragment generation, ports — without realizing the 1.4 GB asset. First real model
run on gfx1201 is the user's first `systemctl --user start`.
