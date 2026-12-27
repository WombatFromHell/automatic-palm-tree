# hm-pyroclast's engine package: the pinned pyroclast tree (tack pin `pyroclast`, github tag)
# built against TheRock's ROCm SDK (tack pin `therock-nixos`). No pin flake is imported, so the
# whole derivation stands on this repo's pins, the way hm-radiance's does. A repo-side change
# would go through `tack patch add pyroclast <file>`; none is needed today, so the pin's tree is
# used raw.
#
# build.rs compiles the HIP kernels with the SDK's clang++ for the named gfx architectures
# (PYROCLAST_CHIPS, comma-separated), and pyroclast's own ccache switch (PYROCLAST_CCACHE=1, the
# ccache on PATH) routes them through the shared bucket. The runtime library is NOT baked in:
# pyroclast dlopens libamdhip64 from PYROCLAST_HIP at start (src/hip.rs), so the unit's
# environment carries the exact file -- nothing here needs an rpath rewrite.
#
# Wired like hm-radiance's: bucket /nix/var/cache/ccache/pyroclast, warn-only guard.
{
  lib,
  pkgs,
  rustPlatform,
  tackPins,
  gpuTargets,
  ccacheLib,
}: let
  # The shared TheRock setup: one SDK for every HIP engine here.
  therockLib = (import ../../lib/therock.nix {inherit lib;}) {inherit pkgs tackPins gpuTargets;};
in
  if gpuTargets == []
  then throw "hm-pyroclast: gpuTargets must name at least one gfx architecture (HIP is the only backend)"
  else
    rustPlatform.buildRustPackage (finalAttrs: {
      pname = "pyroclast";
      version = tackPins._meta.pyroclast.version; # the pin's tag, not a restated literal
      src = tackPins.pyroclast; # the pinned tree as-is; vendored deps only, no crates.io fetch

      # Vendor from the pin's own Cargo.lock, read at eval time: importCargoLock derives the
      # vendor hashes from the lockfile, so a pin bump carries them along -- there is no hash to
      # keep in step with the frozen rev (tack's pin schema rejects extra keys anyway). Two
      # caveats: an upstream git dependency would need cargoLock.outputHashes (or
      # allowBuiltinFetchGit), and a repo-side `tack patch` would turn this lockFile into an IFD
      # -- the package would then need cargoHash back.

      cargoLock = { lockFile = "${tackPins.pyroclast}/Cargo.lock"; };

      # Upstream's own tests fail in the build sandbox for environmental reasons -- cpu::tests::
      # finds_the_cores sees no topology, picture::tests::opens_a_bitmap needs the python+Pillow
      # decoder that only the runtime wrapper carries (src/picture.rs shells out to `python3`).
      # Tests off for packaging, the hm-radiance pattern; installCheck below is the shipped proof.
      doCheck = false;

      env =
        {
          PYROCLAST_ROCM = "${therockLib.rock.sdk}";
          PYROCLAST_CHIPS = builtins.concatStringsSep "," gpuTargets;
          PYROCLAST_CCACHE = "1"; # the ccache on PATH (nativeBuildInputs), with the shared bucket
        }
        // ccacheLib.env "pyroclast";

      nativeBuildInputs = [pkgs.ccache];

      preBuild = ''${ccacheLib.cacheDir "pyroclast"}'';
      postBuild = ''ccache -s | tail -n 6 || true'';

      doInstallCheck = true;

      # --version returns before parsing options or touching a device (src/main.rs), so it runs
      # in a device-less sandbox: the proof is that the binary is linked and loads.
      installCheckPhase = ''
        runHook preInstallCheck
        "$out/bin/pyroclast" --version
        runHook postInstallCheck
      '';

      meta = {
        description = "From-scratch inference engine for NemoChonk/Qwen4 packs on one Radeon";
        homepage = "https://github.com/AlienTekOrigin/Pyroclast";
        mainProgram = "pyroclast";
        license = lib.licenses.unfree; # the Pyroclast noncommercial license
        sourceProvenance = [lib.sourceTypes.fromSource];
        platforms = lib.platforms.linux;
      };
    })
