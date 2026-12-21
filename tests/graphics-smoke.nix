# Build-tier proof that the discovery pins lib/graphics.nix exports actually steer a real Vulkan
# loader. tests/graphics.nix proves the table's shape at eval -- that the paths exist and the
# manifests resolve -- which says nothing about whether the loader *honours* the variable, and
# nothing about the property the whole design rests on: that the pin *replaces* discovery instead
# of joining it, so no host ICD can win over it. Only running the loader proves both.
#
# No GPU is assumed. lavapipe (llvmpipe) is the stand-in device, and its manifest is the one the
# same mesa the table pins ships, read from the table's own VK_DRIVER_FILES directory -- so a mesa
# rename moves this test with the table instead of silently testing a path nothing owns.
#
# Run by hand on this fleet, the amd row's own pin enumerates real hardware (radv on an
# RX 9070 XT); the committed assertions are the portable ones.
let
  s = import ./support.nix;
  inherit (s) pkgs lib;
  g = s.graphics "amd";
  mesa = pkgs.unstable.mesa;
  tools = pkgs.unstable.vulkan-tools;
  icdDir = lib.dirOf g.env.VK_DRIVER_FILES;
in
  # mesa and vulkan-tools are both inputs, not just strings: the sandbox only sees the store paths
  # the derivation declares, so a manifest named by interpolation alone would be absent inside.
  pkgs.runCommand "graphics-smoke" {
    nativeBuildInputs = [tools];
    buildInputs = [mesa];
  } ''
    set -eu

    # The loader honours the pin: lavapipe's manifest yields a device.
    pinned=$(env -i VK_DRIVER_FILES=${icdDir}/lvp_icd.x86_64.json ${tools}/bin/vulkaninfo --summary 2>/dev/null)
    grep -q 'driverName.*llvmpipe' <<<"$pinned"

    # ... and only it. One device means the variable replaced the host's ICD directory rather than
    # adding to it: a host driver would have shown up beside llvmpipe.
    [ "$(grep -c deviceName <<<"$pinned")" = 1 ]

    # The pin is exclusive in the other direction too: a manifest that names nothing yields no
    # device and a failed instance, so the loader does not fall back to whatever the host has.
    # rc is captured rather than left to `set -e` -- nonzero is the assertion.
    rc=0
    env -i VK_DRIVER_FILES=/nonexistent-icd.json ${tools}/bin/vulkaninfo --summary >/dev/null 2>&1 || rc=$?
    [ "$rc" != 0 ]
    [ "$(env -i VK_DRIVER_FILES=/nonexistent-icd.json ${tools}/bin/vulkaninfo --summary 2>/dev/null | grep -c deviceName)" = 0 ]

    touch "$out"
  ''
