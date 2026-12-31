#!/usr/bin/env bats
# tests/run.sh must not report a skipped tier as a pass in CI: a tier whose tool is absent there is
# a coverage loss, not a green run. Stubbed PATH carries none of the tier tools, so the gate runs its
# skip branches only -- ~1s, no eval, no build.
load helpers

@test "CI turns a missing tier tool into a failure" {
  run env CI=1 PATH="$stubs:/usr/bin:/bin" bash "$repo/tests/run.sh"
  [ "$status" != 0 ]
  assert_out "FAIL bats suites [bats not installed]"
  assert_out "skip tests/suite.nix [heavy tier: tests/run.sh --heavy]"
}

@test "locally the same tier is reported as a skip" {
  run env -u CI PATH="$stubs:/usr/bin:/bin" bash "$repo/tests/run.sh"
  assert_out "skip bats suites [bats not installed]"
  assert_out "skip tests/suite.nix [heavy tier: tests/run.sh --heavy]"
  assert_out "skip home [heavy tier: tests/run.sh --heavy]"
  assert_out "skip graphics-smoke [heavy tier: tests/run.sh --heavy]"
}

# The VM tier boots a guest on this machine, so it must never join the eval gate: a suite listed in
# run.sh would boot a VM inside a gate whose whole point is that it only evaluates.
@test "a VM tier suite cannot join the eval gate" {
  local gated="$BATS_TMPDIR/run-with-vm-tier.sh"
  # Inserted after a suite that is mid-list, not after the list's last entry: appending a suite to
  # stub_suites must not silently disable this tripwire.
  sed 's|tests/brave-verify.bats|& tests/vm-check.bats|' "$repo/tests/run.sh" >"$gated"
  run env CI=1 PATH="$stubs:/usr/bin:/bin" bash "$gated"
  assert_out "FAIL tests/vm-check.bats [the VM tier runs separately, not in this gate]"
  rm -f "$gated"
}

# F10: floors count a ledgered file's content, not whether the gate runs it — a suite
# ledgered but missing from stub_suites would prove nothing while the gate stayed
# green. The reverse (run but unledgered) is floors.sh's unfloored check.
@test "a ledgered suite the gate never runs fails the gate" {
  local gate_repo="$BATS_TMPDIR/ledger-repo"
  mkdir -p "$gate_repo/tests" "$gate_repo/lib"
  cp "$repo/tests/run.sh" "$gate_repo/tests/"
  cp "$repo"/lib/*.sh "$gate_repo/lib/"
  cp "$repo/tests"/*.bash "$repo/tests"/*.sh "$gate_repo/tests/"
  cp "$repo/tests"/*.nix "$gate_repo/tests/"
  cp "$repo/tests/suite-ledger.txt" "$gate_repo/tests/"
  echo "tests/orphan-suite.bats assert 1" >>"$gate_repo/tests/suite-ledger.txt"
  run env CI=1 PATH="$stubs:/usr/bin:/bin" bash "$gate_repo/tests/run.sh"
  assert_out "FAIL tests/orphan-suite.bats [ledgered but the gate never runs it]"
  rm -rf "$gate_repo"
}

@test "an unregistered ledgered eval suite fails the gate" {
  local gate_repo="$BATS_TMPDIR/eval-registration-repo"
  mkdir -p "$gate_repo/tests" "$gate_repo/lib"
  cp "$repo/tests/run.sh" "$gate_repo/tests/"
  cp "$repo"/lib/*.sh "$gate_repo/lib/"
  cp "$repo/tests"/*.bash "$repo/tests"/*.sh "$gate_repo/tests/"
  cp "$repo/tests"/*.nix "$gate_repo/tests/"
  cp "$repo/tests/suite-ledger.txt" "$gate_repo/tests/"
  sed -i '/(import \.\/llamaswap\.nix)/d' "$gate_repo/tests/suite.nix"
  run env CI=1 PATH="$stubs:/usr/bin:/bin" bash "$gate_repo/tests/run.sh"
  [ "$status" -ne 0 ]
  assert_out "FAIL tests/llamaswap.nix [ledgered but the gate never runs it]"
  rm -rf "$gate_repo"
}
# ADR-f21cdaed28ee says every shipped shell helper is shellchecked before it ships. The tier must
# pick up a helper nobody listed, so the file list cannot rot back into a hand-maintained one.
@test "a shipped helper nobody listed is still linted" {
  local gate_repo="$BATS_TMPDIR/lint-repo"
  mkdir -p "$gate_repo/tests" "$gate_repo/lib" "$gate_repo/features/hm-demo"
  cp "$repo/tests/run.sh" "$gate_repo/tests/"
  cp "$repo"/lib/*.sh "$gate_repo/lib/"
  cp "$repo/tests"/*.bash "$repo/tests"/*.sh "$gate_repo/tests/"
  printf '#!/usr/bin/env bash\necho hi\n' >"$gate_repo/features/hm-demo/helper.sh"
  # The stub's own `$*` has to survive into the stub file, so the quotes stay single.
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\necho "shellcheck $*" >> "$calls"\n' >"$stubs/shellcheck"
  chmod +x "$stubs/shellcheck"
  run env CI=1 PATH="$stubs:/usr/bin:/bin" calls="$calls" bash "$gate_repo/tests/run.sh"
  assert_call 'features/hm-demo/helper.sh'
  assert_out 'shipped shell lint'
  rm -rf "$gate_repo"
}

@test "heavy mode selects the merged suite deliberately" {
  run env CI=1 PATH="$stubs:/usr/bin:/bin" bash "$repo/tests/run.sh" --heavy
  [ "$status" != 0 ]
  assert_out "FAIL tests/suite.nix [nix-unit not in the devShell]"
}
