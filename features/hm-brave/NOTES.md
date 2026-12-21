# hm-brave: host GPU strategy and why

Derived from `.pi/PLAN-hm-brave-host-gl.md` (slices 1–7) plus a 2026-12 community survey
(`targets.genericLinux.gpu` in Home Manager ≥ 25.11; we pin `release-26.05`, option verified
present). Reuse the strategy, not just the fix: any binary-distribution package here must run both
on NixOS and on standalone hosts (Bazzite).

## Adopted strategy

1. **No sudo, no bespoke script: a declarative nixpkgs-only stack, in two layers.** The package
   carries the GL/VA stack in its rpath (GL via RUNPATH) and wraps only deb-specific needs
   (xdg-utils, driverLink, flags). The driver-discovery pins live once in
   `lib/gpu-vendors.nix`, keyed by the host's `gpuVendor`, and `lib/graphics.nix` turns a row
   into wrapper args against the same unstable mesa —
   so every wrapped app shares one definition against one mesa. VA ships inside nixpkgs mesa
   (radeonsi_drv_video.so; our non-NixOS hosts are AMD-only). The host VA farm that existed in an
   earlier slice was deleted: it only existed because nixpkgs' stack was assumed not to cover VA;
   it does (for AMD).
2. **NixOS:** unchanged — `/run/opengl-driver` exists natively; the driverLink prefix supplies it
   and the other exports are redundant-but-harmless there.
3. **Alternative when sudo is acceptable:** Home Manager `targets.genericLinux.gpu` (a
   `tmpfiles.d` farm at `/run/opengl-driver` on every boot) fixes every nixpkgs GPU app at once.
   Not adopted: it buys breadth across apps, and this repo has one GPU app per host.

## Community landscape (surveyed 2026-12)

| Approach                                                                                           | Model                                                                                                                                                                                                                                                                                                         | Verdict for us                                                        |
| -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| [hm `targets.genericLinux.gpu`](https://home-manager.dev/manual/unstable/usage/gpu-non-nixos.html) | host-level `/run/opengl-driver` farm via tmpfiles.d                                                                                                                                                                                                                                                           | Alternative; needs one sudo per host; fixes all apps, we need one     |
| [NixGL](https://github.com/nix-community/nixGL) (hm `targets.genericLinux.nixGL`)                  | blanket LD_LIBRARY_PATH/env override                                                                                                                                                                                                                                                                          | Rejected — see below; hm's own manual documents its shadowing disease |
| [nix-system-graphics](https://github.com/soupglasses/nix-system-graphics)                          | wrapper family, mesa drivers                                                                                                                                                                                                                                                                                  | Same class as NixGL; no advantage over our scoped approach            |
| [nix-gl-host](https://github.com/numtide/nix-gl-host)                                              | nvidia-proprietary only                                                                                                                                                                                                                                                                                       | N/A (intel/AMD here)                                                  |
| Upstream nixpkgs env exports                                                                       | [steam](https://github.com/NixOS/nixpkgs/blob/master/pkgs/by-name/st/steam/package.nix), [mesa llvmpipe-hook](https://github.com/NixOS/nixpkgs/blob/master/pkgs/development/libraries/mesa/llvmpipe-hook.sh) set `LIBGL_DRIVERS_PATH`, `__EGL_VENDOR_LIBRARY_DIRS`, `LIBVA_DRIVERS_PATH`, `GBM_BACKENDS_PATH` | Our wrapper's env exports follow this convention — not a hack         |

## Why we dropped the nixGL wrapper

nixGL's model is one blanket stack override: it prefixes nixpkgs' GL _and_ VA stack onto
`LD_LIBRARY_PATH`/env for everything the app dlopens. Three consequences made it the wrong tool:

1. **It cannot express per-concern resolution.** Our failures were all _mixing_ problems: host VA
   with nix GL, nix libgbm with nix gallium, nix mesa's gbm backends under a host that has no
   `/run/opengl-driver`. A single-stack override decides resolution by env order for every dlopen,
   so a failure names one library instead of forty candidates (slice 6's "unexplained loader
   paths, one ELFCLASS32 attempt"). Our design splits concerns: GL = nixpkgs mesa/glvnd on
   RUNPATH (scoped to brave's own dlopens), VA = nixpkgs mesa's radeonsi driver, gbm backends =
   one export.
2. **Its nixpkgs mesa carries the same off-NixOS defects we had.** mesa's gbm backend loader
   searches only its compile-time path (`/run/opengl-driver/lib/gbm`), absent off-NixOS; the
   closure also mixes mesa-libgbm 26.1.3 with gallium 26.3.2. nixGL shipped nixpkgs mesa too, so
   it never fixed GPU here — removing it broke VA (host stack needed its own resolution) and GPU
   stayed broken for a packaging reason nixGL shared.
3. **Opacity.** nixGL is a third-party script with its own driver-detection heuristics; the hm
   manual itself warns that wrapped nix programs injecting nix libs break host programs they spawn
   (`GLIBCXX_3.4.31 not found`). When nixGL misbehaves we debug it, not our package.

On NixOS both models converge, so nothing was given up.

## Why this dependency list

`buildInputs` (→ `rpath = makeLibraryPath buildInputs`, patched onto every ELF in `installPhase`)
is the **dlopen surface** of the chromium binary, not just its link surface: brave dlopens the GL
stack (mesa, libglvnd, libgbm, libdrm, vulkan-loader), VA (libva), screen capture (pipewire),
audio (pulse, alsa), and the X11/xcb/glib/gtk/pango/cairo/nss clusters. Two loader facts drive the
rest:

- nixpkgs' glibc loader **never reads the host's `ld.so.cache`**, so on non-NixOS the host's own
  GL/VA libs are unreachable from a nix-interpreted binary anyway.
- **DT_RUNPATH is not transitive**: host libs' own deps (libdrm & co) resolve against their empty
  RUNPATH and die one level deep. nixpkgs' GL/VA dirs are self-consistent (RUNPATHs carry libdrm
  etc.) and contain no general-purpose libs, so putting them on the rpath shadows nothing.

Executables also get `--set-interpreter` to the store glibc (the deb's `/lib64/ld-linux-…` is a
host symlink), `brave-browser`'s shebang to store bash, desktop `Exec=` rewritten off
`/usr/bin/…`, and extraction drops permissions (`--no-same-permissions`) because chrome-sandbox
ships setuid root that a nixbld builder cannot chmod — the namespace sandbox doesn't need it.
The signed checksum is verified inside the build (`verifyPhase`), not by whatever tool moves the
pin. When Brave re-signs an asset at an unchanged tag, `tack` still answers "unchanged" -- a fixed
pin is keyed by its tag -- so `check-signature-drift.sh` relocks it, refusing unless the payload is
unchanged and the signer is one of the fingerprints `_package.nix` pins.

## Wrapper strategy (dual-host, one code path)

Package layer — `makeWrapper` always runs, no script body:

- `LD_LIBRARY_PATH` ← `${driverLink}/lib`: live on NixOS, a no-op elsewhere (dir absent).
- `PATH` ← xdg-utils (brave shells out).
- `--add-flags` when the feature overrides them.

Graphics pins — `lib/graphics.nix` over the `lib/gpu-vendors.nix` row for the host's
`gpuVendor`, exported as `makeWrapperArgs` the package's own wrapper sets:

- `LIBGL_DRIVERS_PATH` / `LIBVA_DRIVERS_PATH` ← `${mesa}/lib/dri`: nixpkgs mesa's DRI and VA
  drivers (radeonsi on AMD).
- `GBM_BACKENDS_PATH` ← `${mesa}/lib/gbm`: mesa's gbm backend loader only searches its
  compile-time path (`/run/opengl-driver/lib/gbm`), absent off-NixOS — anything forcing a gbm
  device (restored tabs, dmabuf buffers) crash-loops the GPU process without it.
- `__EGL_VENDOR_LIBRARY_FILENAMES` ← `${mesa}/share/glvnd/egl_vendor.d/50_mesa.json` and
  `VK_DRIVER_FILES` ← `${mesa}/share/vulkan/icd.d/radeon_icd.x86_64.json`: EGL vendor and Vulkan
  ICD discovery pinned to the same mesa, so neither falls through to host scan dirs
  (`/etc/glvnd`, `/usr/share/vulkan/icd.d`) where a host-built driver could be dlopened.

The discovery pins use `--set` (absolute store paths, never append a host value, and a stale
pin inherited from an old generation cannot outrank the new wrapper's); only `LD_LIBRARY_PATH`/`PATH`
prefix, since inheritance there is intended.

### Env leakage stance

`LD_LIBRARY_PATH` is the only var that extends library _search_ — the one that can poison a host
child's whole resolution. Off-NixOS ours contains only `${driverLink}/lib`, a path that does not
exist on the host (inert), and on NixOS it is the sanctioned driver dir; nothing here ever
prefixes nixpkgs lib dirs onto it. The discovery vars are absolute store paths, not search
extensions: a child cannot pick up a nixpkgs lib _through_ them, and glvnd's dlopen of
`libGLX_mesa` goes via the vendor JSON's absolute paths, not RUNPATH search. The one residual —
the vars inheriting into `xdg-open` children — is scrubbed: brave's wrapper PATH points at a
store copy of xdg-utils that `--unset`s every row's names (`scrubbedXdgUtils` in
`lib/graphics.nix`), so
xdg-open children never see them.

Rejected alternatives: tmpfiles `/run/opengl-driver` symlink (cleaner leakage, but a root-owned
out-of-band file plus a manually-synced profile — drift-fragile, the thing the flake pin exists
to prevent); bwrap private namespace (browser-sandbox nesting for a problem we don't have);
shell-init stripping (nixGL's own design — covers terminals only and breaks nixpkgs apps launched
from a terminal).

GL deliberately stays on nixpkgs mesa/glvnd via RUNPATH: deterministic, pinned by the flake, and
immune to host drift. Host GL/VA was tried once (slice 6, then a host-VA farm) and reverted:
host libs die one level deep under nixpkgs' loader (empty RUNPATH, no `ld.so.cache`), and the
farm's transitive-NEEDED walk was the brittle part. The nixpkgs stack covers AMD end to end.
Known coupling: nixpkgs' radeonsi VA driver is userspace against the host kernel's amdgpu —
the same coupling every nixGL user lives with; if a kernel/mesa ABI drift ever breaks decode,
the fix is the gpu-module farm or a mesa pin, not a host farm.

## Checklist for the next dual-host derivation

1. Binary dist? `patchelf --set-interpreter` + `--set-rpath` on every ELF; store shebangs;
   rewrite absolute `Exec=`/paths; handle setuid helpers by dropping modes, not by requiring them.
2. GPU libs: first check whether the nixpkgs stack covers the host's GPU vendor (mesa ships
   radeonsi/r600/nouveau/virgl VA drivers + gbm backends); if yes, wrap with `lib/graphics.nix`
   (one shared definition; pass the same mesa pin the package builds against).
   A host-closure farm is the last resort (brittle: transitive NEEDED walks, loader-path
   roulette); `targets.genericLinux.gpu` when sudo is acceptable and multiple apps need it.
3. Enumerate what the app **dlopens** vs links; dlopen targets (GL/VA/capture/audio) need an
   explicit strategy, linked targets are fine on rpath alone.
4. Never blanket-prefix host dirs onto `LD_LIBRARY_PATH` (shadowing + order roulette). Farm the
   host closure you actually need, concern by concern, symlinking transitive NEEDED except glibc
   sonames.
5. Off-NixOS traps catalogued here: no `/run/opengl-driver` (until the gpu module fixes it); nix
   loader ignores `ld.so.cache`; DT_RUNPATH non-transitive; mesa gbm compile-time path; host
   `/bin/bash`, `/lib64/ld-linux`.
6. Keep one wrapper code path; put the host split behind an early exit keyed on a fact that
   differs (`[ -e /run/opengl-driver/lib ]`), not on a config flag.
7. Pin wrapper text in a layout fixture (`tests/brave-layout.nix` re-runs the real
   unpack/install over a synthetic deb and greps the wrapper); shellcheck the script; verify
   runtime facts (brave://gpu, decode/encode) by hand after a switch.
8. Known ceiling: closure mixes mesa-libgbm 26.1.3 with mesa/gallium 26.3.2 — the skew is inside
   nixpkgs itself (same pin, `libgbm` simply versions differently), so a `libgbm.version ==
mesa.version` assert would fail today; don't add one. Harmless in practice (gbm backend ABI is
   stable, `GBM_BACKENDS_PATH` points at the 26.3.2 dir, runtime-verified); pin to one mesa if a
   future mesa ever tightens the ABI.

See `.pi/PLAN-hm-brave-host-gl.md` for the slice history (what was tried, what was reverted and
why) and `tests/brave-layout.nix` for the assertions this notes describes.
