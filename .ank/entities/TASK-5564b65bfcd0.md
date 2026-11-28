---
id: TASK-5564b65bfcd0
type: task
slug: brave-verifies-its-signed-checksum-in-the-build
title: Brave verifies its signed checksum in the build, with the script local to the feature
created: 2026-11-28T21:22:57Z
author: josh@methyl-bazzite
status: done
scope:
  - features/hm-brave/verify.sh
  - features/hm-brave/_package.nix
  - tests/brave-verify.bats
  - tests/suite-ledger.txt
  - lib/updater.sh
  - tests/run.sh
blocked_by: []
done_criteria: |
  features/hm-brave/verify.sh holds Brave's checksum proof and features/hm-brave/_package.nix runs it as a stdenv build phase: the script gpg --verifies the vendored checksum.sha256.asc against the vendored checksums-key.asc keyring, refuses a signer whose fingerprint is not one of those metadata.json pins, and refuses a checksum whose hex is not the hash the .deb is pinned to -- a foreign signature or a mismatched hex fails the build, not merely the gate report. The script and the signed checksum live in features/hm-brave/, never lib/, the script is linted by the gate's shellcheck list, and tests/brave-verify.bats proves both refusals with real gpg and throwaway keypairs.
criteria_by: creator
verify: [gate]
method: tdd
proof:
  - type: test
    ref: local/3077ef8bc35a@4be3f26
    tree: scope/28edfb771bac
    criteria: f47fedd6f819
    verifier: gate@dc484de6fdb9
    via: verifier
schema: 4
version: 4
---

Brave is the one pin whose trust is not the fetched hash: upstream publishes a signed checksum, and ADR-58c006321359 makes that signature the discriminator for which release channel is trusted. Today that proof runs only in lib/updater.sh at pin time, so it dies with the updater (ADR-181df59203c4 deprecates it). This task moves the proof into the build itself, where it outlives the updater.
The proof lives in features/hm-brave/verify.sh and runs as a stdenv phase: gpg --verify the vendored checksum.sha256.asc against the vendored checksums-key.asc keyring, refuse a signer outside the fingerprints metadata.json pins, then compare the checksum hex to the hash the .deb is pinned to. The signed checksum is vendored rather than fetched, because a checksum fetched over the same channel as the deb proves nothing, and a build-phase fetch needs a hash we would have to pin anyway. lib/updater.sh writes the two files when a pin moves, so they stay in sync until Brave migrates to tack.
Tests are real gpg against throwaway keypairs: a signature from a key we do not vendor must fail the build, and a checksum whose hex disagrees with the pinned hash must fail it too.
