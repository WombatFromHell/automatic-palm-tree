# flakeroot

## Contents

Live outline with line numbers: `grep -n '^## ' README.md`.

- Getting a machine onto this flake
- Installing a drive from scratch (`install.sh`)
- The drive itself (`terraform.sh`)
- Everyday commands
- Adding a host
- Adding a feature
- Where the detail lives

One Nix flake that builds every machine's config. A host is a file under `hosts/` listing the
features it wants; the loader discovers it and emits `nixosConfigurations.<host>` plus
`homeConfigurations.<user>@<host>`. Everything below runs from the repo root.

## Getting a machine onto this flake

| Situation                                            | Command                                                     |
| ---------------------------------------------------- | ----------------------------------------------------------- |
| NixOS host, Nix already installed                    | `./bootstrap.sh propyl`                                     |
| Non-NixOS host (Bazzite, Fedora) — Home Manager only | `./bootstrap.sh josh@methyl-bazzite`                        |
| Box with no Nix at all                               | `./bootstrap.sh --standalone --install josh@methyl-bazzite` |

`bootstrap.sh` passes the registry caches as `--option extra-substituters` and
`--option extra-trusted-public-keys`, so a fresh machine fetches instead of compiling; `--option`
survives `sudo` and needs no trusted user. The `--standalone` form installs Nix through the pinned
upstream installer, adds the invoking user to `extra-trusted-users`, and restarts `nix-daemon`.
`--install` also installs Home Manager, from the release the flake pins. `--rebind <dir>` puts the
store on a persistence volume, and is refused once `nix` is on PATH — clear an existing Determinate
install first with `sh <(curl -s https://install.determinate.systems/nix) uninstall`. With no
target it prints one status line and stops; `--help` prints the usage.

Day 2 onward, once Nix is installed:

```bash
export NH_FLAKE="$HOME/.config/flakeroot"   # tells nh which flake to build
nh os switch                                # NixOS host: system + Home Manager
nh home switch                              # Home Manager only
```

A Home-Manager-only host has no `nixos-rebuild` step. After a NixOS switch `/etc/nix/nix.conf`
carries the caches from `flakeCache.enable`, so plain `nh` is enough from then on; set
`flakeCache.enable = []` to build everything locally.

## Installing a drive from scratch (`install.sh`)

`install.sh` runs a host's drive in stages — `prepare` reads the host and drive and checksums the
partition table, `terraform` lays out the recipe, `deploy` runs `nixos-install`, `postdeploy` writes
ssh keys and passwords, `reboot` reboots. One confirm per stage, asked right before that stage
writes; `destroy` and `--yes-wipe-all-disks` are never passed.

```bash
./install.sh --dry-run propyl                  # every stage, nothing written
./install.sh --stage prepare,terraform propyl  # read the drive, then partition it
./install.sh --stage deploy,postdeploy propyl  # install, then ssh keys and passwords
```

`--stage` takes a comma list and runs the stages in the order given; the default is `all`. `deploy`
refuses until `terraform.sh --verify` passes on the drive, and `reboot` refuses until root and an
admin have real passwords, which `postdeploy` sets. `--root` and `--scratch` point the install root
and the scratch drive elsewhere; `--force` is the testing override.

## The drive itself (`terraform.sh`)

`terraform.sh` is the only thing here that touches a drive, and `hosts/<host>/terraform.json` is the
layout it acts on. Its tools come from the devShell, so run it there:

```bash
nix develop --command bash terraform.sh --emit                                          # what the drive describes
nix develop --command bash terraform.sh --dry-run --recipe hosts/methyl/terraform.json # plan only
nix develop --command bash terraform.sh --recipe hosts/methyl/terraform.json --mount /mnt
nix develop --command bash terraform.sh --recipe hosts/methyl/terraform.json --verify
```

`--emit` prints JSON on stdout and every human decision on stderr, so redirecting it is the
workflow: `./terraform.sh --emit > hosts/<host>/terraform.json`. One entry per partition carrying a
filesystem; a blank partition carries no intent and is never guessed, so anything left out is named
on stderr. The one thing a drive cannot show is a partition you intend to create, so expect one
hand edit:

```bash
jq '.partitions += [{name: "root", label: "nixos", fs: "ext4", size: "rest", mount: "/"}]' \
  emitted.json > hosts/<host>/terraform.json
```

`owns: true` reproduces the layout from zero, `owns: false` adopts what exists and appends. It must
equal the host's `ownsWholeDisk`, and `install.sh` refuses the mismatch. `--record` writes the
filesystem identities `mkfs` was told into the recipe itself — commit that file, then `nix flake
check`; the `terraform` stage calls it as its last act, so a drive that was never laid out is never
recorded as if it were. DESIGN.md's **Drive layout** section carries the field rules and why mounts
come from the recipe.

## Everyday commands

| Command                                                                | What it does                                                                                                                                                                                                                                                                                                                                                                                  |
| ---------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `nix flake show`                                                       | list the discovered configs                                                                                                                                                                                                                                                                                                                                                                   |
| `nix run .#mdrender`                                                   | preview README.md, DESIGN.md and TEST_DESIGN.md at `http://127.0.0.1:8000`, which lists them (`PORT=8019` moves the port): a loopback `node:http` server that answers only those routes, mermaid streamed from the pinned `mermaid` bundle in `.tack/pins.toml` so diagrams draw offline, and an edit reloads the open page. Extra docs go in as arguments; `.ank/` notes are never previewed |
| `nix run .#style`                                                      | alejandra + statix on every `.nix`, shfmt + shellcheck on every `.sh` and `.bats`, oxfmt on the markdown — run it before committing                                                                                                                                                                                                                                                           |
| `nix run .#cache-check <host>`                                         | eval-only pre-flight: which caches the host's enabled features require but do not substitute from; exit 1 names them                                                                                                                                                                                                                                                                          |
| `bash tests/run.sh`                                                    | the gate; `--drive` adds the drive tier (terraform.bats, the VM fixture eval)                                                                                                                                                                                                                                                                                                                 |
| `nix develop`                                                          | the tools the repo needs: bats, parallel, shellcheck, shfmt, jq, gnupg, tack, and terraform.sh's disk tools                                                                                                                                                                                                                                                                                   |
| `tack update [PIN]`                                                    | moves the pins declared in `.tack/pins.toml` into `.tack/pins.lock.json`; a pin frozen by rev only moves by a deliberate rev edit                                                                                                                                                                                                                                                             |
| `bash tests/vm-shell.sh <host> [--push HOST] [--boot] [--script FILE]` | VM tier, outside the gate: boots the config in qemu, optionally pushes a closure onto a guest drive and boots what was installed; needs `/dev/kvm`                                                                                                                                                                                                                                            |
| `bash tests/build-harness.sh -- <attr>`                                | peak, swap and wall for one build under one memory scope; not part of the gate, because it builds                                                                                                                                                                                                                                                                                             |

The gate prints `ok tests/<suite>.nix` per suite and a `peak=` line for each capped eval. Going over
the memory cap is a failure (`exit 137`), not a hang. TEST_DESIGN.md has the tiers and the numbers.

## Adding a host

Host files are records, not modules, and shared parts live in `hosts/methyl-base/`. A directory
under `hosts/` is a NixOS host (`default.nix`, plus `nixos.nix` and `home-<user>.nix` picked up
automatically); a bare `hosts/<name>.nix` is Home-Manager-only.

```nix
# hosts/methyl-bazzite.nix — Home Manager only
{hostLib, ...}: let
  myHome = {pkgs, ...}: { home.packages = with pkgs; [cachix pkgs.unstable.herdr]; };
in
  hostLib.mergeHome (
    hostLib.profiles ./methyl-base ["standalone"]
    ++ [{system = "x86_64-linux"; homeModules.josh = [myHome];}]
  )

# hosts/propyl/default.nix — NixOS, reuses a profile and adds one feature
{hostLib, ...}:
hostLib.mergeModules (
  hostLib.profiles ../methyl-base/profiles ["methyl-common"]
  ++ [{features = ["nixos-kait2en"];}]
)
```

`hostLib.profiles <dir> [names]` loads `<dir>/<name>.nix`; `mergeModules` merges lists by first
occurrence and lets later records win on scalars, so a variant states only its diff. `mergeHome` is
`mergeModules` plus `isNixOS = false`, and throws if you list a `nixos-*` feature. `name`,
`osUsernames`, `adminUsernames` and `hmUsernames` are derived by the loader — a host file that sets
one is rejected. Keep `hardware-configuration.nix` per-host: import it in that host's own
`nixos.nix`, never in a shared profile.

| Option                               | Default    | Meaning                                                                      |
| ------------------------------------ | ---------- | ---------------------------------------------------------------------------- |
| `system`                             | —          | required, e.g. `x86_64-linux`                                                |
| `isNixOS`                            | `false`    | build a NixOS system for this host                                           |
| `features`                           | `[]`       | feature names from `features/` — the single source of truth                  |
| `users.<name>.enabled`               | `true`     | include the user in `osUsernames`                                            |
| `users.<name>.isAdmin`               | `false`    | add `wheel` to `extraGroups`; meaningless on a HM-only host                  |
| `users.<name>.hmEnabled`             | `true`     | `false` creates the NixOS user but skips its home config                     |
| `ownsWholeDisk`                      | `false`    | the drive is NixOS's alone, so `terraform.json` may partition the whole disk |
| `nixosModules`, `homeModules.<user>` | `[]`, `{}` | extra module paths beyond the features                                       |

## Adding a feature

`features/<name>/` is auto-discovered — no registration. A directory may hold `nixos.nix`,
`home.nix`, `_overlays.nix`, and for a pinned package `_package.nix`:

- the `nixos-*` / `hm-*` prefix marks the primary platform; a feature shipping both files is a
  hybrid (`nixos-kde`, `nixos-oom`)
- a feature a host lists that has no file for that platform is skipped; a name that does not exist
  throws with the available list
- `_overlays.nix` is a **module** (`{config, lib, inputs, ...}: { config.nixpkgs.overlays = ...; }`),
  not a bare overlay function — a file returning `[ final: prev: ... ]` contributes nothing, because
  the loader feeds modules to nixpkgs and only a module can be gated on a feature option
- a feature that pins a package keeps the rev in `.tack/pins.toml` and unpacks `tackPins.<name>`, or
  reads a flake package through `flakePackages.<name>.<system>.default`

Sibling modules are plain module files: `{config, flakeHost, pkgs, ...}: { ... }`, with `pkgs.unstable`
for packages that need a newer version.

## Where the detail lives

- DESIGN.md — layout, loader pipeline, host ergonomics, drive layout and recipe schema, cache chain,
  pins, credentials, build RAM
- TEST_DESIGN.md — gate shape, memory caps and measured peaks, what each suite covers, build
  telemetry, the VM tier, what is deliberately not covered
- `.ank/` — the ADRs those documents cite
