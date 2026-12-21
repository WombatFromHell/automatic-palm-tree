# DESIGN — Architecture

Last grounded 2026-12-06 @ 6b1fd0d: inventories and counts re-checked then (`ls features/`,
`ls hosts/`, targeted greps); measurement figures are historical snapshots — re-measure with
`tests/build-harness.sh` before quoting them.

## Contents

Live outline with line numbers: `grep -n '^#' DESIGN.md`.

- Layout
- Loader pipeline
- Host authoring ergonomics
- Drive layout
- NixOS module composition
- Home Manager composition
- Cache chain
- Pins
- Input boundary
- Build RAM
  - What to run
- User-facing ergonomics
- Credential records
- Appendix — Build RAM measurements (historical)

Plain flake (no flake-parts). Everything the flake exposes is produced by `./lib`, which is
split by concern: discovery, validation, package sets, and config builders. Hosts and features
are data; the loader is the only place that knows how they combine.

## Layout

```
flake.nix          # outputs only: nixosConfigurations, homeConfigurations, checks
lib/               # pure loader, one concern per file
  default.nix      #   composition root: wires the files below, builds one pkgs per host
  host-options.nix #   host record schema (facts / authoring / derived, split by ownership)
  hosts.nix        #   discovery + validation + enrichment
  host-lib.nix     #   host-facing composition: mergeModules, mergeHome, profiles
  features.nix     #   feature discovery + resolveFeaturePaths (unknown feature = throw)
  builders.nix     #   nixosSystem / homeManagerConfiguration, module order
  filesystems.nix  #   mountsFromRecipe, mkUnitMounts, joinUnitMounts, unitName:
                   #   the terraform.json -> fileSystems / mount-unit bridge (see "Drive layout")
  cache-check.sh   #   script behind apps.cache-check (eval-only cache pre-flight)
  style.sh         #   formatter runner behind apps.style
  mdrender.sh      #   preview server behind apps.mdrender (rendered docs + live reload)
modules/           # NixOS/HM modules the loader always imports
  cache-registry.nix caches.nix feature-options.nix host-facts.nix nix-settings.nix
  warnings-gate.nix defaults/{nixos,home-manager}.nix packages/{pyz-wrapper,pinned-release}.nix
features/<name>/   # nixos.nix, home.nix, optional _overlays.nix; private helpers are _*.nix
hosts/             # host records: <name>.nix or <name>/ (nixos.nix + home-<user>.nix
                   #   + terraform.json, the drive layout terraform.sh reproduces)
                   #   methyl (KDE gaming) · methyl-nixos (GNOME; niri-spicy on,
                   #   libvirtd off, spice-vdagent as a guest) · propyl (T2 laptop) ·
                   #   methyl-test (minimal host the VM tier deploys, see TEST_DESIGN.md) ·
                   #   methyl-bazzite (standalone HM) · methyl-base/ (shared records + profiles,
                   #   not a host: no default.nix)
tests/             # eval-only suite (see TEST_DESIGN.md); nix-eval.sh caps each eval in RAM
                   #   bats tiers run against PATH stubs; terraform.bats + disk-fixture.bash drive
                   #   real mkfs/blkid/sfdisk on sparse loop files; deploy-loop.sh needs root
bootstrap.sh       # day-zero switch: cache urls/keys via --option, then switch
install.sh         # staged installer: prepare / terraform / deploy / postdeploy / reboot
terraform.sh       # the only thing here that touches a drive (ADR-b77ec913151f)
lib/drive-*.sh     #   the drive work terraform.sh reads, one concern per module: identity,
                   #   recipe, table, resolve, mount, emit, verify, owned
lib/confirm.sh     # one confirm per destructive step, shared by install.sh and terraform.sh
```

45 features: 19 home-only, 16 NixOS-only, 10 with both a `home.nix` and a `nixos.nix`;
2 carry an `_overlays.nix` (`nixos-cachyos`, `nixos-niri`).

## Loader pipeline

```mermaid
flowchart TD
  I["inputs: nixpkgs, nixpkgs-unstable, home-manager + 7 tool inputs"] --> D["lib/default.nix"]
  D --> HO["host-options.nix<br/>schema: facts + authoring + derived"]
  D --> H["hosts.nix<br/>discover hosts/ → validate → enrich"]
  H --> HD["host records<br/>name, system, isNixOS, users,<br/>features, nixosModules, homeModules<br/>+ derived name / osUsernames / adminUsernames / hmUsernames"]
  D --> F["features.nix<br/>discover features/ → discoveredFeatures"]
  HD --> P["hostsWithPkgs<br/>pkgs + pkgs.unstable + flakePackages + tackPins"]
  F --> P
  P --> B["builders.nix"]
  B --> NC["nixosConfigurations.&lt;host&gt;"]
  B --> HC["homeConfigurations.&lt;user&gt;@&lt;host&gt;"]
  NC --> O["flake.nix outputs"]
  HC --> O
  O --> C["checks.&lt;system&gt;.nixos-&lt;host&gt; / home-&lt;user&gt;@&lt;host&gt;"]
```

`supportedSystems` is derived from the configurations themselves
(`config.pkgs.stdenv.hostPlatform.system`), so a host targeting a system we do not check cannot
hide behind a missing check.

## Host authoring ergonomics

Host files are records, not modules. They are validated against the schema, so an unsupported
field is an error naming the option, and a derived field cannot be authored.

`system` defaults to `x86_64-linux` in the option schema, so host files do not restate it; a
host targeting another system overrides the default. A regenerated `hardware-configuration.nix`
may carry `nixpkgs.hostPlatform` again — it is `mkDefault` and redundant with the package set
the builders import, so it cannot conflict.

```mermaid
flowchart LR
  A["&lt;host&gt;.nix<br/>{system, isNixOS, users, features, modules}"] --> V["hostOptions validation"]
  B["&lt;host&gt;/default.nix<br/>+ nixos.nix + home-&lt;user&gt;.nix"] --> V
  V --> M["hostLib<br/>mergeModules: scalars last-wins, lists dedupe by first occurrence<br/>mergeHome: standalone shape, throws on nixos-* features<br/>profiles dir [names]: load and merge"]
  M --> R["enriched host record"]
```

Feature lists are the single source of truth: `features = ["nixos-niri" "hm-tmux"]` resolves to
`features/nixos-niri/nixos.nix` and `features/hm-tmux/home.nix`. A name with no module for the
platform contributes nothing; a name that does not exist throws at evaluation with the available
list. Listing two kernel-pinning features (`nixos-cachyos`, `nixos-kait2en`) also throws — both
write `boot.kernelPackages` at `mkDefault`, and the module system would only report "defined
multiple times" with no host name.

Hosts are composed from shared records rather than duplicated: `hosts/methyl-base/{core,base,
graphical,gaming,extras,nixos-defaults}.nix` plus `hosts/methyl-base/profiles/` chain through
`hostLib.mergeModules` (`methyl-kde → methyl-gaming → methyl-common → core/base/graphical`).
Discovery also accepts symlinked feature dirs, symlinked host files and symlinked module files,
because `readDir` reports `"symlink"` for a checkout pointing at another tree.

## Drive layout

One file describes the drive and both sides read it. `terraform.sh` is the only code allowed to touch
a disk (ADR-b77ec913151f); `install.sh --stage terraform` is its caller. `owns` decides the direction:
`true` reproduces the layout from zero (refusing a DOS table, a signature across the whole drive, and
any signature no entry claims), `false` adopts what already exists — label symlink, then signature +
GPT type, then a blank partition carrying the entry's name, then creation into an aligned free gap —
and never resizes or rewrites a partition another OS owns. Adopting an existing ESP is an entry
resolved by signature, not a flag.

The config reads the same file at eval: `fsLib.mountsFromRecipe` turns each mounted entry into a
`fileSystems` item, so a mount can never name a device the run will not create
(ADR-62773e12d275). A btrfs entry that declares `subvolumes` contributes one mount per member -- the
same tree `terraform.sh` stages, since ADR-887173ed9424 moved the tree from the host into the recipe:
the mount inherits the entry's device, fsType and options, appends `subvol=<name>`, and sets
`neededForBoot` on a `boot: true` member. Options therefore have two homes —
`terraform.sh` mounts the drive with, `fileSystems` is what NixOS mounts at boot — and fsLib keeps
them one-way: `extraOptions` appends, `options` replaces the whole list. An override on a
recipe-derived mount is the only way the two sides can disagree, and nothing in the gate catches it.

Staging mounts the tree it creates (ADR-97fb20bfd175): owned mode mounts each sibling of `@` under the
install root at the path the host mounts it at — `@nix` at `/nix`, `@home` at `/home`, `@log` at
`/var/log`, `@cache` at `/var/cache`, `@swap` at `/var/lib/swap`, `@snapshots` at `/.snapshots` — with
the root's options, and `install.sh --stage deploy` refuses before its prompt while any declared path
is not live under the root. That guard is not cosmetic: `nixos-install` writes the closure into `@`
when `/nix` is unmounted, and the boot mount of an empty `@nix` over `/nix` then hides it —
`/nix/store` empty, stage 2's init missing, `emergency.target`.

Filesystems are named by UUID (ADR-8cd71b226ffb, assigned rather than recorded by
ADR-e14303caba55). A mounted entry carries `uuid`, and `fsLib` derives `/dev/disk/by-uuid/<uuid>`
instead of `/dev/disk/by-label/<label>`: a label is unique only inside one drive, and every host here
declares the same two labels, so a second drive or another install answers the same name. The uuid is
in the recipe before the drive exists — where an entry declares none, `terraform.sh` derives one by
hashing `<host>/<partition name>`, a v4 UUID, or a 32-bit volume serial (`05A7-605A`) for vfat — and
`mkfs` is told it: `mkfs.ext4 -U`, `mkfs.btrfs -U`, `mkfs.xfs -m uuid=`, `mkfs.fat -i`. So the
filesystem answers to a name the recipe already knew, eval needs nothing from the drive, and the same
recipe reproduces the same drive. `--record` writes those identities into
`hosts/<host>/terraform.json` itself: committing that file is your act, not a stage, and a run that
failed leaves it untouched. A filesystem this run adopted keeps the uuid it carries, and `--verify`
refuses a partition carrying a different one; `install.sh --stage deploy` refuses while a mounted
partition declares none.

**Schema.**

| field        | rules                                                                                                                                                                                                         |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `owns`       | `true` reproduces the layout from zero, `false` adopts what exists and appends. Must equal `flakeHost.ownsWholeDisk` — `install.sh` refuses the mismatch, and refuses an owning host with no file at all.     |
| `disk`       | optional `/dev/disk/by-id/...`; only meaningful on a drive with nothing to identify it by, and must resolve (`realpath -e`). `owns: true` always needs it (`--disk` also works): a wipe cannot be discovered. |
| `partitions` | layout order. Exactly one entry mounts `/`, and that entry must carry a `label` — mkfs is what creates it.                                                                                                    |

| entry field  | rules                                                                                                                                                                                                                                                                                                                                                                                                                           |
| ------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `name`       | handle printed in the plan and by `--emit` (lowercased label, anything else folded to `-`; `esp` for an unlabeled vfat, `p<N>` otherwise). Not a device name.                                                                                                                                                                                                                                                                   |
| `label`      | filesystem label, written by `mkfs -L`/`-n` and compared by `--verify`. Omit where the filesystem has none — a foreign ESP is found by its `vfat` signature or GPT type.                                                                                                                                                                                                                                                        |
| `fs`         | `ext4`, `vfat`, `btrfs`, `xfs`. Anything else refuses: terraform.sh does not format it.                                                                                                                                                                                                                                                                                                                                         |
| `size`       | bytes, `K`/`M`/`G`, or `rest`. Required when a partition has to be created, and on every entry when `owns: true`; omitted means "adopt whatever it is". `rest` takes what is left of the last gap — a second `rest` gets nothing and refuses.                                                                                                                                                                                   |
| `type`       | sfdisk typecode (`EF00`, `83`) or GUID, compared as a GUID against `sfdisk --json`. This is the partition _type_, not `PARTUUID`.                                                                                                                                                                                                                                                                                               |
| `mount`      | `/` makes the entry the root, `vfat` makes it the ESP. `--mount` (default `/mnt`) must resolve to the root entry.                                                                                                                                                                                                                                                                                                               |
| `uuid`       | the filesystem UUID, read back off the drive by `--record`. It names one filesystem where a label is unique only within one drive; `--verify` refuses a UUID the drive no longer carries, and a UUID on a partition this run would format refuses, because `mkfs` invents one.                                                                                                                                                  |
| `options`    | comma list, no spaces. Defaults per filesystem (`ext4` `noatime`, `btrfs` `noatime,compress=zstd`, `xfs` `noatime,logbsize=256k,noquota`, `vfat` `fmask=0077,dmask=0077`); `"options": ""` means the kernel's, not the fallback. Btrfs-only options on a non-btrfs entry, or xfs-only on a non-xfs entry, refuse.                                                                                                               |
| `subvolumes` | Array on the btrfs entry mounting `/`: `{name, mount, boot}` per member. `@` is required and mounts `/`; `boot: true` sets `neededForBoot`, so systemd mounts it before `nix.mount`. `terraform.sh` creates and stages exactly this list, and a recipe that declares none gets the fallback tree. Refused: a tree on another partition or filesystem, a second `@`, a duplicate mount, or `subvol=` in the entry's own options. |

## NixOS module composition

```mermaid
flowchart TD
  1["modules/caches.nix<br/>owns flakeCache: enable, required, ready"] --> 2["resolveFeaturePaths(features, nixos)<br/>+ resolveFeaturePaths(features, overlays)"]
  2 --> 3["modules/feature-options.nix<br/>extraGroups namespace"]
  3 --> 4["modules/host-facts.nix<br/>config.flakeHost"]
  4 --> 5["modules/nix-settings.nix<br/>nix.settings + nix.package"]
  5 --> 6["modules/defaults/nixos.nix<br/>hostName, kernel, users.users, extraGroups"]
  6 --> 7["modules/warnings-gate.nix<br/>any config warning fails the build<br/>(imported by defaults/nixos.nix)"]
  7 --> 8["host.nixosModules<br/>host-local modules, incl. hardware-configuration.nix"]
  8 --> 9["home-manager module<br/>useGlobalPkgs, useUserPackages, users.&lt;user&gt;"]
  9 --> 10["nixpkgs.pkgs = host pkgs"]
```

Caches come first because feature modules gate on `config.flakeCache.enable` — e.g. `nixos-niri`
swaps niri for the spicy build only when its cache is substituted from. `modules/defaults/nixos.nix`
adds the warnings gate, sets `nix.extraOptions = "fallback = true"` (substitute when a cache serves
the path, build it ourselves only when it does not) and pins the default kernel at
`mkOverride 1100`, so a kernel feature's `mkDefault` still wins while a host's plain assignment
overrides both. Feature overlays are
modules that set `nixpkgs.overlays`, so they are appended to the pinned set at eval time and can
be gated on options; host `pkgs` is threaded in last so a host can pin its own package set.

## Home Manager composition

```mermaid
flowchart LR
  subgraph NixOS["NixOS host"]
    U["home-manager.users.&lt;user&gt;"] --> UM["hostModules + homeModules.&lt;user&gt;"]
  end
  subgraph Standalone["Standalone host"]
    S["homeConfigurations.&lt;user&gt;@&lt;host&gt;"] --> SM["hostModules + targets.genericLinux.enable"]
  end
  UM --> HM["home-manager modules<br/>graphics pins exported to hm-brave's wrapper (lib/graphics.nix)"]
  SM --> HM
```

`useGlobalPkgs` means Home Manager shares the host package set, so gated overlays reach user
packages too; Home Manager modules must not set `nixpkgs.overlays`.

## Cache chain

```mermaid
flowchart LR
  R["modules/cache-registry.nix<br/>url + publicKey per cache"] --> C["modules/caches.nix"]
  C --> S["nix.settings.extra-substituters<br/>extra-trusted-public-keys"]
  C --> W["config.warnings when a required cache<br/>is not enabled"]
  C --> A["assertion: unknown required cache name"]
  R --> B["bootstrap.sh<br/>nix eval --raw → --option<br/>(pre-nixosInstall: root, no config yet)"]
  W --> G["modules/warnings-gate.nix<br/>the warning fails nix build /<br/>nix flake check / switch"]
```

## Pins

Every pin is declared once in `.tack/pins.toml` and resolved into `.tack/pins.lock.json`. The
vendored resolver `.tack/default.nix` turns each lock entry into a fetched source plus `_meta`
(rev, version, sha256, url), which is what a feature's `_package.nix` unpacks or builds.

```mermaid
flowchart LR
  T[".tack/pins.toml<br/>url, tag pattern, frozen, sha256"] --> L[".tack/pins.lock.json<br/>resolved rev / version / hash"]
  L --> R[".tack/default.nix<br/>tackPins: fetched source + _meta"]
  R --> K["features/&lt;name&gt;/_package.nix<br/>src = tackPins.&lt;name&gt;"]
  U["tack update [PIN]"] --> T
  U --> L
```

A pin frozen by rev never moves on its own: bumping it is a deliberate edit of the rev with its
sha256 re-fetched. Every other pin follows the tag pattern in its declaration, so `tack update`
moves it and rewrites the hash in the same pass.

`tackPins` and `flakePackages` are injected into every package set by `lib/default.nix` — one set
per _system_, not per host, since every host here is x86_64-linux — so a feature reads them like a
build dependency rather than threading arguments. Feature overlays are not baked into that set:
they arrive as `nixpkgs.overlays` modules, appended at eval time.

An asset pin may be a binary upstream never ships: `hm-ghostty` pins the pkgforge Ghostty
AppImage and its `_package.nix` unpacks it (`--appimage-extract`) into the store as an AppDir —
static launcher, bundled libs, and the resource trees Home Manager's `programs.ghostty` reads
(`share/ghostty`, `share/terminfo`, `share/bat`, `share/glib-2.0/schemas`, `share/systemd/user`,
`share/dbus-1/services`). Nothing is compiled, nothing is patchelf'd, and nothing wraps it: the
launcher resolves its own AppDir from `/proc/self/exe` and exports the resource and driver search
paths from there, so the feature installs the raw derivation and nothing is injected at runtime. The
AppDir's desktop entry and icon are moved to `share/applications` and `share/icons/hicolor`, which
is where Home Manager's profile (`~/.nix-profile/share`, already on `XDG_DATA_DIRS`) surfaces them
for app launchers and `update-desktop-database`; the entry's `Exec=ghostty` resolves through the
profile's `bin`, the same way `home.packages` puts the binary on `PATH`.

Not AppImages: a `_package.nix` shipping a prebuilt ELF binary (the Chromium deb, the zed
tarball) takes its patchelf contract from `lib/prebuilt-elf.nix` — one rpath (the compiler plus
every build input) and one interpreter (the `$NIX_CC` snippet, read at build time from whatever
compiler the consumer builds with) — and keeps its library inventory in a sibling `_libs.nix`:
names only, resolved through the package set by a callPackage default into both `buildInputs`
and the rpath, so the two cannot diverge and a missing name fails the eval by name. Repo
convention: a package with more than six library input deps earns a `_libs.nix` (today
`hm-brave` — split `linked`/`dlopened` so the rpath carries the GL/VA stack ldd cannot see —
and `hm-zed`); below the threshold the list stays inline in `_package.nix`. `hm-polystrata`
predates the contract and keeps its own patchelf calls: it rewrites the same interpreter
string, but its rpath (glibc + the bundled ROCm dirs) is a different contract.

Prebuilt binaries get no wrapper — nixGL is deleted (ADR-9fd8be7c1555). `hm-brave` is the one
feature that consumes `lib/graphics.nix`: the helper exports `makeWrapperArgs` and the package
sets its GL/VA discovery pins inside its own wrapper, onto the same unstable mesa the package
rpath lists, over a package that already scrubs its own `xdg-utils` copy
(`features/hm-brave/NOTES.md`). The pins are arguments to the one derivation rather than a
layer composed around it, so `programs.chromium`'s `.override` when
`features.brave-browser.passwordStore` is set keeps the wrapper it was built with. There is no `graphics.wrap`: a symlinkJoin wrapper sugar sat here with no caller and no test, and its reason for existing — preserving a wrapped package's `pname`/`version` so identity suites could compare base against wrapper — died with the composition it protected. `makeWrapperArgs` is the whole surface; a package the flake does not own re-derives a dozen lines from it when one appears. `hm-zed` and `hm-ghostty` install their raw `_package.nix`
derivation into their program options and `hm-dsh` into `home.packages`, so each program module
installs its package exactly once and nothing lands in `home.packages` twice.

## Input boundary

The lock carries seven nixpkgs trees (ours ×2, plus beryl-utils, kait2en, niri-spicy,
nix-cachyos-kernel, xilo). None uses `follows`, and that is the boundary: forcing one to follow
ours would evaluate it against a rev its CI never built, so every path it publishes from its own
cache stops matching — the CachyOS and KaiT2en kernels would rebuild locally, on the host with
the least RAM. The caches named in `modules/cache-registry.nix` are the same story: each is
somebody else's build of their own rev, so nothing here may repin them.

## Build RAM

Evaluation, not the builder, is what a host build costs here: a host's
`system.build.toplevel.drvPath` peaks at ~2.1GB and a standalone profile's
`activationPackage.drvPath` at ~1.4GB, and almost all of it is the configuration's own module
evaluation — forcing `config.warnings` alone peaks at ~2.0GB. On a RAM-constrained host a plain
`nixos-rebuild switch` can therefore swap or be OOM-killed mid-eval.

Run host builds inside a transient scope, so the limit kills the process instead of thrashing.
`bootstrap.sh` does this for its own rebuild; anything run by hand takes the same shape:

```bash
systemd-run --user --scope --unit="rebuild-$$.scope" \
  -p MemoryHigh=2600M -p MemoryMax=3072M -p MemorySwapMax=1024M \
  sudo nixos-rebuild switch --flake .#<host>
```

The cap is 3072 rather than 2560 because a cold host eval measures ~2.3GB (appendix): 2560 leaves
too little headroom, and a colder run would be killed. `MemoryHigh` throttles and reclaims before
the hard cap, and `MemorySwapMax` halves the cap so a spill stays bounded instead of filling the
swap device. The unit name carries the pid because a scope killed by OOM stays `failed` in
systemd's unit table and a second `--unit` with the same name refuses with "already loaded".

The build itself is not bounded here: realisation runs in the root `nix-daemon`, outside the scope
(measured ~1.15GB throughout). Bounding that needs a daemon drop-in with `MemoryMax`, which this
flake does not install.

The eval gate's cap (1792MB in `tests/run.sh`) bounds the suite, not a build — it is below a host
build's eval. `flake.nix` reads check systems off the host records instead of forcing every
configuration's `config.pkgs`, which keeps naming the checks at ~15MB rather than ~510MB.

`tests/build-harness.sh` measures this instead of guessing it: one scoped `nix build` per
attribute, the scope's peak (the eval cost, since evaluation happens in the client process the
scope runs), `nix-daemon.service`'s peak (the realisation cost, which no flag here bounds), and
what the dry-run says about fetches vs builds:

```bash
bash tests/build-harness.sh --cap 4096 --build -- .#nixosConfigurations.methyl.config.system.build.toplevel
```

The eval cache is not a lever for a NixOS config: it helps flake metadata and cheap attributes,
not module evaluation, so neither `bootstrap.sh` nor a rebuild passes `--no-eval-cache` — there is
nothing to save (the one measurement is in the appendix).

Attribution comes from forcing one attribute per scoped process rather than guessing it: ~1.25GB
of methyl's toplevel eval is the closure of packages the host actually installs, and disabling
every enabled feature one at a time moved the toplevel peak by under 40MB — which is why no
feature trimming is proposed here. Each number is one command — a derivation through
`tests/build-harness.sh`, anything cheaper through a scoped eval:

```bash
bash tests/build-harness.sh --cap 3000 -- .#nixosConfigurations.methyl.config.system.build.toplevel
tests/nix-eval.sh 3000 -- nix eval --impure \
  --expr '(builtins.getFlake (toString ./.)).outputs.nixosConfigurations.methyl.config.warnings'
```

**Parallelism does not pay here.** `nix-eval-jobs` workers are separate Nix processes that cannot
share the evaluated nixpkgs or the eval cache with their siblings, so `--workers` above 1 is not
affordable on this flake's configs; and `workers * max-memory-size` is one budget for all workers
combined, not per-worker headroom. Cores are available for free _inside_ one process
(Determinate's parallel evaluation shares a single evaluator heap), but one expression holding
every config is the _higher_-memory shape. This flake therefore runs one target per process —
what `nixos-rebuild` and `-m probe` do. Measurements: the appendix.

**Upstream Nix is the evaluator policy.** Upstream measured the lightest of the three evaluators
tried here, at the lowest wall time, and Determinate's extras (lazy trees, eval cache,
parallel-eval) do not buy the RAM back. NixOS hosts get upstream by default
(`modules/nix-settings.nix` sets `nix.package = lib.mkDefault pkgs.nix`) and no host overrides
it: the `nixos-lix` feature was deleted after that measurement, and `tests/configs.nix` asserts
`nix.package.pname == "nix"` on every host so it cannot come back. The appendix carries the
per-evaluator numbers and the caveat that matters most: the host has since moved on, so re-measure
before quoting them.

`features.iets.enable` is the one opt-in exception to that, and it changes PATH, not the evaluator
a build uses: `features/hm-iets/_classic.nix` mirrors `config.nix.package`'s `bin` and re-points
`nix`, `nix-build`, `nix-shell` and `nix-instantiate` at the pinned `iets` binary, which evaluates
in-process and execs the real Nix for anything it does not implement (`nix flake`, `nix run`,
`nix store`, a non-local installable). The override does not depend on module order or on which
side declares the feature: Home Manager's generation is `$HOME/.nix-profile`, and NixOS puts it
ahead of `/run/current-system/sw` in a login PATH, so one `home.packages` entry covers both host
modes and nothing here sets `meta.priority`. The farm mirrors the Nix the host selected and
`nix.package` stays upstream's -- the daemon, `nixos-rebuild` and `home-manager switch` never run
iets, which `tests/iets.nix` asserts on both sides.

### What to run

Every prospective host, one attribute each, scoped at 2560MB (`MemoryHigh=2304MB`,
`MemorySwapMax=1280MB`) through `tests/build-harness.sh` (per-host numbers: the appendix).

The strategy this flake follows:

- **One closure: plain `nix` / `nixos-rebuild`, scoped.** Upstream Nix is the lightest evaluator
  measured here (appendix). The fast clients were culled on those numbers: the Lix-linked
  evaluator keeps a flat ~2.3GB floor whatever the host and spills 0.7–1.0GB into swap under the
  cap, saving seconds on methyl and running _slower_ on propyl; `nix-fast-build` delegated to it
  and inherited the cost, and neither tool activates a system generation, so a rebuild needs
  `nixos-rebuild` regardless. `nix.just` therefore runs `nix build`, `nixos-rebuild`, and
  `home-manager switch`. The `nhm`/`nos` recipes hand build and activation to `nh`, which calls
  plain `nix build` itself and elevates on its own, so there is no second evaluator — but nh's own
  `--dry` builds for real and only skips activation, so the cheap preview stays
  `njust os-build --dry-run`. `features/hm-njust/home.nix` no longer installs
  `pkgs.nix-fast-build` / `pkgs.nix-eval-jobs`. `bootstrap.sh` uses `nixos-rebuild` inside a scope
  and nothing else.
- **One attribute per process.** A single expression holding every config is the higher-memory
  shape (appendix), and `nix-fast-build`'s pipelining was never affordable here: each worker is a
  separate Nix process, so a pair cost ~4.7GB cold.
- Parallel evaluation is Determinate-only — `eval-cores` and `parallel-eval.cc` are not in
  [NixOS/nix](https://github.com/NixOS/nix) or [Lix](https://github.com/lix-project/lix), whose
  evaluator stays single-threaded (upstream multi-threaded eval,
  [NixOS/nix#8711](https://github.com/NixOS/nix/pull/8711), regresses and is unmerged) — so there
  is nothing to configure on this flake's upstream Nix. `eval-cache` is universal and defaults to
  `true`.
- `GC_INITIAL_HEAP_SIZE=2G` (what `nix.just`'s dry-run sets) is not a RAM hammer: Boehm reserves
  address space and only faults pages it actually uses (measured: swap 0 and near-identical peaks
  with and without — appendix).

## User-facing ergonomics

Currently exposed:

```mermaid
flowchart LR
  E["nix flake check"] --> CK["checks.&lt;system&gt;.*"]
  E2["nix build .#nixosConfigurations.&lt;host&gt;.config.system.build.toplevel"] --> NC["system derivation"]
  E3["nix build .#homeConfigurations.&lt;user&gt;@&lt;host&gt;.activationPackage"] --> HC["HM activation derivation"]
  E4["bootstrap.sh &lt;host&gt;"] --> RB["systemd-run --user --scope (MemoryMax=3072M)<br/>sudo nixos-rebuild boot --install-bootloader<br/>+ registry urls/keys via --option"]
  E5["tack update [PIN]"] --> UP[".tack/pins.toml → .tack/pins.lock.json;<br/>a frozen pin moves only by a deliberate rev edit"]
  E6["bootstrap.sh --standalone [--install] [--rebind[=DIR]]"] --> IN["upstream installer, ostree plan:<br/>--enable-flakes, --persistence <dir> for a relocated store,<br/>then extra-trusted-users + nix-daemon restart;<br/>--rebind refused once nix is on PATH"]
  E7["credsctl (on PATH)<br/>list, encrypt, decrypt [--env], rm, init [--from-ssh], keys, get,<br/>set, rekey, recipients, protected, verify"] --> CR["credential records, one file each<br/>name.cred = systemd-creds, sealed to this machine<br/>name.sops.json / name.sops.yaml = sops, portable"]
  E8["nix run .#apps.&lt;system&gt;.cache-check &lt;host&gt;"] --> CF["eval-only cache pre-flight (lib/cache-check.sh):<br/>which caches the host's enabled features require<br/>but do not substitute from"]
  E9["nix run .#apps.&lt;system&gt;.style"] --> ST["lib/style.sh: every .nix through alejandra + statix,<br/>every .sh/.bats through shfmt + shellcheck, markdown through oxfmt (.ank excluded)<br/>tools from the app's runtimeInputs, not the host profile"]
  E13["nix run .#apps.&lt;system&gt;.mdrender [files...] [PORT]"] --> PR["loopback preview of the named markdown files:<br/>node:http serves only those routes, mermaid comes from the mermaid pin,<br/>an edit reloads the page already open"]
  E10["nix develop"] --> DEV["curl jq nix bats parallel shellcheck shfmt nix-unit gnupg tack<br/>+ terraform.sh's disk tools (util-linux,<br/>dosfstools, mtools, e2fsprogs, xfsprogs):<br/>where `tack update` and terraform.bats run"]
  E11["install.sh --stage prepare|terraform|deploy|postdeploy|reboot <host>"] --> INS["staged installer on the target drive:<br/>prepare read-only + partition-table checksum,<br/>terraform through terraform.sh (--verify decides whether the stage asks),<br/>deploy nixos-install --root, postdeploy ssh keys + passwords,<br/>one confirm per stage (--force is the testing override)"]
  E12["terraform.sh --emit | --recipe <file> [--verify] [--record]"] --> DRV["reproduce hosts/<host>/terraform.json on its drive<br/>and re-read the drive before reporting success;<br/>mkfs is told the uuid the recipe declares;<br/>--record writes the identities into the recipe it was given"]
```

`bootstrap.sh --standalone` is the host-side bootstrap for a machine that is not NixOS. It runs the
upstream installer with the **`ostree` plan** (the plan for immutable root filesystems),
`--enable-flakes`, and `--persistence <dir>` when `--rebind` names the volume the store should live
on — the installer owns the `/nix` bind mount, so this repo writes no `nix.mount` unit. It then
appends `extra-trusted-users` for the invoking user, because caches injected with `--option` are
ignored for an untrusted user, and re-checks `nix store info` after the daemon restart so a trust
step that did not take effect cannot report success.

It installs only when `nix` is not on PATH, and `--rebind` is refused past that point — the store
bind only happens while the installer is running, so a flag that could silently do nothing is
refused instead. A box that already has a Nix install is cleared by hand first, through
the installer's own uninstaller:

```bash
/nix/nix-installer uninstall
./bootstrap.sh --standalone --install josh@bazzite
```

The gate checks this behaviour through `tests/bootstrap.bats` (stubs, no root), not through Nix eval.

The only output still absent is `packages`: nothing here is a library another flake imports.
Style is not a gate step — see TEST_DESIGN.md.

## Credential records

`home.nix` ships one script on `PATH` (`config.packages` in the shared `mkHomeConfig`) plus `sops`
itself, and both backends speak one record shape at mode `0400`: a `.cred` holds **exactly one
secret**, a `*.sops.*` record is a map whose **fields are the secrets**, in
`~/.local/share/credentials` (`CREDS_DIR`, `CREDS_ROOT`, or `CREDENTIALS_DIRECTORY` inside a generated
unit — a chain only `credsctl` spells). Records are immutable, so changing a value is `set`, `rekey`,
or `rm` and encrypt again; plaintext only ever goes to stdout. One `credsctl` carries both backends —
`list`, `encrypt NAME [FILE]` / `encrypt FILE...`, `decrypt NAME...`, `decrypt --env NAME... [-- CMD]`,
`decrypt FILE`, `rm`, and the sops half: `init [--from-ssh]`, `keys`, `get FIELD FILE`, `set`, `rekey`,
`recipients`, `protected`, `verify` — with exit codes 1 usage / 2 no such record / 3 encrypt or decrypt
failed. The
**extension picks the backend**: `<name>.cred` is `systemd-creds`, sealed to this machine (UID +
machine-id) and read silently by a unit; `<name>.sops.json` and `<name>.sops.yaml` are sops — the
suffix is the shape on disk, the fields are read as json either way — portable across hosts because
sops opens the age identity file itself (`SOPS_KEYS_CMD` runs only when that file is missing or
unreadable), which is also why a systemd unit or an elevated push can read one.

A record is one file, but sops looks its keys up as two files, and they belong to different halves.
`credsctl` takes these knob names; the ones it hands to `sops` are `SOPS_AGE_KEY_FILE` and
`SOPS_AGE_KEY_CMD`:

| knob set here                         | file                                                                                               | half                                        | why                                                                                                                                                                                                                                                                                                          |
| ------------------------------------- | -------------------------------------------------------------------------------------------------- | ------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `SOPS_AGE_FILE` → `SOPS_AGE_KEY_FILE` | the age identity file, default `~/.config/sops/age/keys.txt`                                       | **private** — the key that opens records    | sops reads its key material with `open()`, not through a subprocess, so the file must be readable where sops runs; an identity file outranks the wallet command below (`run_sops` only falls back to it when the file is missing or unreadable)                                                              |
| `SOPS_KEYS_CMD` → `SOPS_AGE_KEY_CMD`  | how to fetch a key at rest — `kwallet-query` in KWallet's age folder (default), `printenv` as CI's | **private**, only on demand                 | one process, no TTY, no pincode dialog; the key never lives on disk between uses                                                                                                                                                                                                                             |
| `SOPS_RECIPIENTS`                     | an **optional** recipient file, default `~/.local/share/credentials/recipient`                     | **public** (an `age1…` public key per line) | read only if the user made one; its keys join the rules below, deduped. Nothing creates or appends to it — the recipients live in the rules file                                                                                                                                                             |
| `SOPS_RULES`                          | a `.sops.yaml` of creation rules, default `.sops.yaml` beside the records                          | **public**                                  | which recipients a new record gets — a _policy_, not a key source; `credsctl` still writes it, then encrypts a stream with `--age` on `/dev/stdin` plus `--config /dev/null`, because sops would otherwise re-read a rules file from the current directory and no `path_regex` in one can match `/dev/stdin` |

Everything upstream of that first row stays **ssh**: the ssh keypair is the origin, kept
`0600` and locked, and its age half is disposable — regenerating it with the same command is how
you replace a lost identity, and nothing here copies, unlocks or rewrites the ssh files.
`credsctl init --from-ssh <keypair>` derives that disposable half once, in the same call that writes
the rules, and that call is the whole bridge: a recipient file or a rules file
alone cannot say where the key came from. It needs **both** halves (`<keypair>` and
`<keypair>.pub`, checked before anything is converted): the public half through `ssh-to-age -i`
for the recipients, the private half through `ssh-to-age -private-key`, and the passphrase of a
protected origin comes from **one place** — the terminal, read with echo off into a single
variable, unless a caller with no terminal (a unit, a script, a GUI launcher) exported
`SSH_TO_AGE_PASSPHRASE` first. The question is asked _before_ anything is converted or written, so
a run that cannot get the passphrase leaves no temp file and no half-written identity; with
neither source the read fails, nothing is written, and the message names what to export. A blank
read is refused rather than tried. `ssh-to-age`'s own call runs `</dev/null` so it cannot reach a
terminal behind the script's back, and that variable is its only passphrase input — measured on
the release nixpkgs ships, 1.2.0: `strings` finds `SSH_TO_AGE_PASSPHRASE` and no
`--stdinpass`, and the usage block lists only `-i`, `-o`, `-private-key`. `ssh-to-age` is not
`ssh` and never consults `SSH_ASKPASS`, so wiring an askpass helper into this path is dead config.
A rerun on the same identity is recognised by the `# created: ssh-to-age from …` line; deriving
over an identity that already holds a _different_ keypair is refused, because records sealed to the
old recipient would stop opening — that is a rotation (`init` without `--from-ssh`, then
`recipients` and `rekey`), not a rewrite.

The KDE askpass noise (`Configuration file "~/.config/ksshaskpassrc" not writable`, plus Qt's
fontconfig lines) is `ksshaskpass`'s own doing, not something this flake changed: it wants to write
that file under a `~/.config` this repo keeps `0700`. KDE's own askpass call is
`konsole --ksshaskpass`, which passes no helper name, so Konsole keeps KDE's path; nothing in
`hm-creds` may grow an askpass dependency. `features/hm-creds/USAGE.md` carries the one command
that raises a dialog on demand.

xilo's seam is one line: `features/hm-xilo` adds `xilo-wrapped` beside upstream's own
`programs.xilo` package, and its whole job is `xilo-wrapped [<record> --] <xilo args...>`: name one
credsctl record — `XILO` when you name none — and exec `credsctl decrypt --env <record> -- <CLI> <args>`.

The one thing it decides is which of the record's keys acts. `cache`, `token` and `gc` — the
commands whose own help calls `--token` an admin token — run as the record's
`XILO_ADMIN_TOKEN` when it holds one, because a manage key may not push and a push key
cannot administer; `status`, `push`, `use` and `fsck` act as `XILO_TOKEN` whatever else
the record carries, and a record with no manage key acts as itself rather than failing.

**Backend choice.** A suffix on a name names the backend, and a record's fields are the variables
the CLI reads, so one sops record fills a whole call: `XILO.sops.yaml` holding `XILO_URL`,
`XILO_CACHE` and `XILO_TOKEN` is one decrypt, where systemd-creds costs one per secret. That is the
reason to prefer sops for a cache credential; systemd-creds stays the backend for a secret a unit
mounts.

**Why naming makes the two agree.** The wrapper resolves nothing: it hands the name to `credsctl`,
which owns the store, so `CREDS_DIR`, `CREDS_ROOT` and `CREDENTIALS_DIRECTORY` reach it without the
wrapper knowing, and a name credsctl cannot find is its own exit 2. A unit still sets
`CREDENTIALS_DIRECTORY` (its `CredKey`/`CredExec` chain) rather than `CREDS_DIR`.

**Failure semantics.** A record that cannot be read is credsctl's failure — exit 2 with no such
record, 3 for one it cannot decrypt — and stops the run rather than running xilo on a credential
that is not live; plain `xilo` beside the wrapper keeps upstream's saved profile for anyone who
wants it. hm-creds is a host's own line to write — the feature list is the gate, no enable flag —
so a host that lists hm-xilo alone gets one stderr line naming the missing script instead of a
wrapper that fails with `command not found`.

The gate pins all of it: `tests/creds.bats` and `tests/creds-sops.bats` drive the scripts against
PATH stubs that record argv — the flags `systemd-creds`, `sops`, `age-keygen` and `ssh-to-age`
actually receive are asserted, the exit codes are the assertion, and one real round trip per
backend runs on the host `PATH` and `skip`s when that binary is absent. `creds-sops.bats` also plants
a `ksshaskpass` stub whose only job is to fail loudly, so a derivation that ever reaches an askpass
helper is caught here rather than on someone's terminal. `tests/xilo.bats` runs the wrapper with a
stub CLI behind `XILO_PROGRAM`, so argv, the child's environment, and the CLI's exit status are
asserted rather than inferred. `tests/shellwrap.nix` builds both scripts from the feature
modules that ship them, which is where shellcheck, the shipped `runtimeInputs` (`jq`, `sops`, `age`,
`ssh-to-age` for `credsctl`, and no askpass helper among them) and xilo's baked
store path are proved — a wrapper whose store-path marker survived would exec a literal nothing can
run, and it fails the gate instead of a person's first push.

## Appendix — Build RAM measurements (historical)

Snapshot from one 3-core box (~4.6GB free), measured with Determinate Nix 3.21.7 unless noted.
The host has since moved on (`nix --version` reports 2.35.4), so **re-measure with
`tests/build-harness.sh` before quoting any figure here**; the rules in "Build RAM" above do not
depend on them. The colder figures came from a probe harness that since left the tree; they stand
as measurements, not as a tool that ships.

### Cold eval peaks

methyl 2365MB/13s, methyl-nixos 2261MB/23s, propyl 2284MB/12s, the standalone activation package
1325MB/8s, with the daemon holding ~1.15GB throughout. A 2048MB cap let the methyl eval through at
1845MB — close enough to the limit that a colder run can be killed, which is why the scope is
3072MB.

### Eval cache

Warming the eval cache moved methyl to 2364MB/12s against 2363MB/13s cold — no lever for a NixOS
config.

### Attribution

For methyl the spine (module evaluation alone, `.config.system.stateVersion`) is 229MB, the
installed package list (`.config.environment.systemPackages`) is 1475MB, `.config.warnings` is
2067MB and the toplevel is 2363MB. For the standalone profile the spine is 200MB, HM's warnings
202MB, the activation package 1324MB, and the wrapped Ghostty package alone 446MB.

### Cores and parallelism

| what                                                      | peak   | swap   | wall         |
| --------------------------------------------------------- | ------ | ------ | ------------ |
| one host config, cold, `eval-cores 0`                     | 2363MB | 0MB    | 13s          |
| all three configs in one expression, cold, `eval-cores 0` | 3063MB | 1000MB | 37s          |
| the same, `eval-cores 4`                                  | 3063MB | 729MB  | 32s          |
| two `nix-eval-jobs` processes side by side, cold          | 4743MB | 2048MB | 21s (killed) |
| the same pair with the eval cache warm                    | 3807MB | 1500MB | 17s (killed) |

- [Discourse](https://discourse.nixos.org/t/parallel-evaluation-comes-to-determinate-nix/68934)
  reports the same worker-isolation wall for a multi-config CI flake.
- Determinate's
  [parallel evaluation](https://determinate.systems/blog/parallel-nix-eval) shares a single
  evaluator heap, so `--option eval-cores 4` cost the same 3063MB and saved 5s. A NixOS toplevel is
  mostly a serial thunk chain, so the win is ~13% rather than the 4x reported for `nix flake show`.

### Which evaluator

Same attribute (methyl's toplevel), three evaluators, each run directly inside the scope, cap
3000MB so swap stayed 0. Determinate 3.21.7 wraps Nix 2.34.8; the Lix CLI here is 2.95.4.

| evaluator                           | one config       | all configs in one process               | cheap suite |
| ----------------------------------- | ---------------- | ---------------------------------------- | ----------- |
| upstream Nix 2.34.9 (`nixpkgs#nix`) | **1712MB / 10s** | **3062MB / 29s** (swap 573MB)            | 10-55MB     |
| Determinate Nix 3.21.7              | 2363MB / 12s     | 3063MB / 37s cold, 32s at `eval-cores 4` | 16-48MB     |
| Lix 2.95.4 CLI                      | 2163MB / 11s     | 4204MB / 55s (swap 1699MB)               | 0-10MB      |

Upstream won both axes on this flake: ~650MB less per config than Determinate and ~1.1GB less on a
bulk eval, at the lowest wall time.

### Per-host dry-run peaks

Scoped at 2560MB (`MemoryHigh=2304MB`, `MemorySwapMax=1280MB`) through `tests/build-harness.sh`:

| host                       | `nix build --dry-run` (what `njust` runs) | `nix-eval-jobs`, now removed |
| -------------------------- | ----------------------------------------- | ---------------------------- |
| methyl                     | **1698MB / 0MB swap / 22s**               | 2306MB / 1047MB swap / 18s   |
| methyl-nixos               | 1556MB / 0MB / 15s                        | 2305MB / 680MB swap / 16s    |
| propyl                     | 1488MB / 0MB / 9s                         | 2304MB / 783MB swap / 17s    |
| josh@methyl-bazzite (home) | 980MB / 0MB / 6s                          | 1832MB / 0MB / 9s            |

### GC_INITIAL_HEAP_SIZE

`GC_INITIAL_HEAP_SIZE=2G` measured 2362MB against 2375MB without it, swap 0 both ways.
