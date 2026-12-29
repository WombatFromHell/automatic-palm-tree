---
id: ADR-e51277deda61
type: adr
slug: pinned-deb-deb-assets-unpack-rewrite-and-gate-on
title: "pinned-deb: .deb assets unpack, rewrite, and gate on the upstream release check"
created: 2026-12-29T17:07:35Z
author: josh@methyl-bazzite
status: accepted
scope:
  - modules/packages/pinned-deb.nix
  - tests/pinned-deb.nix
constraint: |
  A pinned .deb asset ships through the pinned-deb helper: dpkg-deb unpacks it, lib/prebuilt-elf.nix rewrites its ELF (interpreter + rpath), runtime payloads install beside the binary, and installCheck runs the upstream release gate (version stamp plus health proof) — while pinned-release.nix stays the pattern for assets that need no rewrite.
ratified: dac4b82b1f51
anchor: 33f0a5d5050e64f281dc78776f37c48eba0d6aa4
verified:
  - by: josh@methyl-bazzite
    at: 2026-12-29T18:35:19Z
schema: 4
version: 2
---

hm-brave's inline dpkg-deb extraction is the only .deb consumer today; its signed-checksum
chain is Brave-specific and stays. hm-mitos is the second .deb consumer and the first that
needs the extraction shared, so the binary pattern deepens as a sibling helper rather than a
change to pinned-release.nix (whose no-rewrite contract is asserted elsewhere) or a migration
of hm-brave (deferred by choice).

The helper mirrors pinned-release's contract shape — pin and src are passed in, version comes
from the pin record only (ADR-9076), sourceProvenance is binaryNativeCode, and the derivation
declares the single platform its asset was published for (ADR-e83e). The install check runs
the upstream release gate the way mitos' own release workflow does (`ms --version` + `ms
--health rust`), so the build proves the runtime wiring, not just that bytes were fetched.
