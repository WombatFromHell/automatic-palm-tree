---
id: LOG-5bded4ac6976
type: log
title: "measured before landing (probe copy, no build-time cost): closure 1415 MB -> 1019 MB, -396 MB."
created: 2026-12-01T05:01:10Z
author: josh@methyl-bazzite
scope:
  - hosts/methyl-test/**
  - hosts/methyl-base/**
  - features/nixos-base/nixos.nix
  - tests/vm-run-push.sh
  - tests/configs.nix
  - tests/run.sh
  - tests/suite-ledger.txt
about: TASK-a55643c22c93
seq: 3
schema: 4
version: 1
---

 Left: pinned nixpkgs source (~197 MB, both nixpkgs.flake pins off - setNixPath cannot survive without setFlakeRegistry, nixpkgs modules/misc/nixpkgs-flake.nix asserts it), documentation (~82 MB), NetworkManager stack (~117 MB: networkmanager 354 + modemmanager 314 + wpa_supplicant 97/unit 225 + dhcpcd 43 + man/doc). Not trimmed, bytes did not say so: libguestfs is in this closure in 0 paths and nowhere in the repo; python3 (201 MB) is install-systemd-boot.sh -> systemd-boot -> python3, i.e. the loader's own installer, so dropping it is a loader change, not a trim. registry-only alone fails the assertion, nixPath-only saves nothing. New configs check names the new nix.nixPath (the channels paths) plus registry {}, docs off, NM off/useNetworkd, and that nixos-defaults + nixos-btrfs still bind; suite-ledger floor for configs.nix 28 -> 32. gate green wall 42s incl configs-methyl-test (4 checks, peak 237MB); vmgate green 2m09s, 16/16, peak_guest_mb=1301 <= 1364.
