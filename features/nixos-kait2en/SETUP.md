# Setting up Apple's Wi-Fi/Bluetooth firmware for nixos-kait2en

The feature ships no firmware. Upstream stopped packaging it: rev `18016d5` of
`github:kaiT2en/KaiT2en-NixOS` ("brcm-firmware: stop packaging Apple's firmware") dropped
`nix/pkgs/brcm-firmware` and turned `hardware.kait2en.firmware` into a `mkRemovedOptionModule`, so
setting it fails evaluation. The cache note in `modules/cache-registry.nix` no longer promises
blobs either. What the feature still ships is the _patched drivers_ the blobs feed —
`hardware.kait2en.wireless`, built against KaiT2en's nixpkgs for a cache hit — and
`hardware.kait2en.{thunderbolt,i915,gpuRuntimePm,apfs}` for the rest.

The blobs are Apple's. They do not go into this repo (git or flake), and they do not go into a
cache we publish (xilopkgs); they may live in the local store of the machine that extracted them.

## What a T2 Mac needs

Upstream's `nix/FIRMWARE.md` (a condensation of the t2linux wiki) is the source of truth: run
`get-apple-firmware` (preinstalled on the t2linux ISO) to pull the `brcmfmac` + `hci_bcm4377`
blobs out of a macOS recovery image or partition, then do its step 2 (imperative, current boot)
to get online. Its step 3 makes the install permanent via `hardware.firmware` — but the recipe
copies `/lib/firmware` into the config directory and `git add`s it, which collides with the
constraint above for a flake.

## Why not just point `hardware.firmware` at a directory on disk

`src = /var/lib/brcm-firmware` (or a `file://` fetch of a hand-made tarball) is an impure
reference: flake eval refuses it without `--impure`. `njust os switch --impure` would work — the
flag parser forwards `--*` to both `nix build` and `nixos-rebuild` — but every other consumer of
this flake evaluates purely: `tests/run.sh` (propyl is the kait2en host, so it drops out of the
suite), `bootstrap.sh`, `install.sh`, `nix flake check`. The repo is deliberately `--impure`-free;
one impure input drags the whole gate with it.

## Routes (decision open)

- **Recovery-image derivation** — what upstream dropped: a fixed-output derivation downloads
  Apple's macOS recovery image (hash pinned per macOS version — the old `firmwareVersion` enum fed
  exactly that) and extracts the brcm blobs. Pure, gate-green, substitutable locally; the cost is
  carrying code upstream removed, and the old package's source is not in the squashed clone — port
  it from t2linux's `firmware.sh` method 5, or recover the pre-squash package.
- **Runtime drop directory** — the blobs live outside the store (e.g. `/var/lib/brcm-firmware/`)
  and an activation script copies them into place. Eval stays pure (a string literal, not a Nix
  path) and no Nix code is carried; the cost is firmware invisible to nix — no gc, no versioning,
  no gate coverage — and a fiddly copy against the store-managed `/lib/firmware`.
- **Impure path** — the smallest diff, and the one that breaks the pure-eval design. Only worth it
  if the gate is willing to go `--impure` too.

Until a route is picked, a first boot is upstream FIRMWARE.md's imperative step; the permanent
install is deferred.
