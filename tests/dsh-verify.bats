#!/usr/bin/env bats
# features/hm-dsh/verify.sh: the release's own SHA256SUMS.txt against the asset it names, no
# network and no eval. What the build must refuse is an asset the manifest does not describe --
# the arm64 release, or a manifest that belongs to another release.

load helpers

setup() {
  harness_stub_dir
  asset="$stubs/deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz"
  head -c 4096 /dev/urandom >"$asset"
  manifest="$stubs/SHA256SUMS.txt"
  printf '%s  deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz\n' \
    "$(sha256sum "$asset" | cut -d' ' -f1)" >"$manifest"
}

verify() {
  run bash "$repo/features/hm-dsh/verify.sh" "$@"
}

@test "a manifest line for the asset passes" {
  verify "$asset" "$manifest" deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz
  assert_status 0
  assert_out "checksum matches"
}

@test "a published checksum that disagrees fails" {
  sed -i 's/^[0-9a-f]\{4\}/0000/' "$manifest"
  verify "$asset" "$manifest" deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz
  assert_status 1
  assert_out "does not match"
}

@test "a manifest naming the other arch's asset fails" {
  printf '%s  deepseek-harness-0.3.0-rc.4-linux-aarch64-unsigned.tar.gz\n' \
    "$(sha256sum "$asset" | cut -d' ' -f1)" >"$manifest"
  verify "$asset" "$manifest" deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz
  assert_status 1
  assert_out "names no"
}

@test "a malformed published checksum fails rather than comparing empty" {
  printf 'not-a-checksum  deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz\n' >"$manifest"
  verify "$asset" "$manifest" deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz
  assert_status 1
  assert_out "malformed"
}

@test "a manifest that is not there fails" {
  verify "$asset" "$stubs/no-SHA256SUMS.txt" deepseek-harness-0.3.0-rc.4-linux-x64-unsigned.tar.gz
  assert_status 1
  assert_out "not readable"
}

@test "a missing asset name fails" {
  verify "$asset" "$manifest"
  assert_status 1
  assert_out "usage"
}
