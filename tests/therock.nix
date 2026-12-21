# Eval-tier checks for lib/therock.nix: the one TheRock setup every HIP engine builds against.
# Nothing builds -- the pin's lib is a pure attrset factory, so forcing the strings below proves
# the shared contract (flags and env anchor at the SDK) without a HIP compile. The engine suites
# (strata, caldera, radiance) prove each package's own wiring separately.
let
  core = import ./support.nix;
  inherit (core) lib ck suite pkgs;
  th =
    (import ../lib/therock.nix {inherit lib;})
    {
      inherit pkgs;
      inherit (pkgs) tackPins;
      gpuTargets = ["gfx1201"]; # the option default every engine host names
    };
in
  suite "therock" [
    # The flags name the SDK's own clang++, so cmake never picks a system ROCm. Token equality,
    # not hasInfix: a store path in a match pattern is rejected (tests/strata.nix's convention).
    (ck "the flags name the SDK compiler"
      (builtins.elem "-DCMAKE_HIP_COMPILER=${th.rock.sdk}/lib/llvm/bin/clang++"
        (lib.strings.splitString " " th.hipFlags)))
    # The env anchors every HIP variable at the SDK, so a stray system ROCm cannot leak in.
    (ck "the env anchors at the SDK"
      (th.hipEnv.ROCM_PATH
        == "${th.rock.sdk}"
        && th.hipEnv.HIP_PATH == "${th.rock.sdk}"
        && th.hipEnv.HIP_PLATFORM == "amd"))
    # The device bitcode flag travels with the flags, so the engine finds its kernels at run time;
    # its SDK anchoring is proved by the two checks above (a literal pattern keeps this one safe).
    (ck "the flags carry the device bitcode" (lib.hasInfix "--rocm-device-lib-path=" th.hipFlags))
  ]
