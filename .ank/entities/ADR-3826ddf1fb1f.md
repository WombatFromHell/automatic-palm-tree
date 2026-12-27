---
id: ADR-3826ddf1fb1f
type: adr
slug: hm-pi-installs-a-pinned-pi-like-tui-release-asse
title: hm-pi installs a pinned pi-like TUI release asset
created: 2026-12-27T23:00:47Z
author: josh@methyl-bazzite
status: accepted
scope:
  - features/hm-pi/_package.nix
  - features/hm-pi/home.nix
  - tests/home.nix
  - .tack/pins.toml
  - .tack/pins.lock.json
constraint: |
  hm-pi installs a pinned pi-like TUI release asset as a self-contained store tree, exposes its CLI entry point, preserves required runtime resources beside the executable, and derives version, hash, and platform from tack without a PiG-specific wrapper.
supersedes: ADR-f26489539adb
ratified: 0881c9a921e6
anchor: 0c9c9f176c3f08fff4f6fc95a8d03bdb6634555a
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-27T23:01:31Z
schema: 4
version: 2
---

Replace the PiG-specific PIG_USE_PI_DIRS wrapper with a generic pinned-TUI asset contract. The current instantiation is Pi-Bolt pi-bolt-v1.7.3: its linux-x64 archive contains pi-bolt-linux-x64/pi and pi-start plus package.json, theme/, native/, and other runtime resources. Keep the required tree beside the executable, remove docs/, assets/, and examples/ during install, and expose bin/pi (and bin/pi-start when shipped). The fixed tack pin supplies the archive URL and sha256; the pi-bolt-v* release line and full-tag URL are declared in .tack/pins.toml. No separate SHA256SUMS input is needed for archive integrity unless upstream signature verification is separately required.
