# hm-valinor's engine package: the pinned Valinor release asset (tack pin `valinor`,
# github:chaples55/valinor-llm, tag v1.1.10, frozen) plus its published .sha256 (tack pin
# `valinor-checksum`). No compilation: the asset ships prebuilt x64 HIP binaries. The derivation
# copies the tree, patches every ELF's RUNPATH so the bundled libraries and TheRock's ROCm
# runtime resolve, and proves the layout with a loader trace (a device-less sandbox cannot
# initialize HIP, so `--version` is not safe here).
#
# Pin requirements (.tack/pins.toml): `valinor` (release asset) and `valinor-checksum`
# (the published .sha256 file), both frozen at v1.1.10.
#
# Runtime libraries: the therock-nixos pin (ROCm 10.2.0) supplies libamdhip64.so.7,
# libhipblas.so.3, librocblas.so.5 and libomp.so. OpenSSL and libstdc++ come from nixpkgs.
{
  lib,
  stdenv,
  patchelf,
  tackPins,
  pinnedAssetPlatform,
  openssl,
  pkgs,
  gpuTargets ? ["gfx1201"],
}: let
  # The pinned release asset and its published checksum. Both are fixed-output fetches:
  # tack stores the download as a single file (unpack = "file"), so $src is the tarball itself.
  asset = tackPins.valinor;
  checksumFile = tackPins.valinor-checksum;
  pin = tackPins._meta.valinor;

  # TheRock runtime: the same SDK resolution hm-strata, hm-caldera and hm-pyroclast use.
  # mkTheRock returns {rock, hipFlags, hipEnv, runtimeRpath}; we need rock.runtime and rock.core.
  therockLib = (import ../../lib/therock.nix {inherit lib;}) {
    inherit pkgs tackPins;
    inherit gpuTargets;
  };

  # The runpath the patched binaries need: the bundled libs sit beside them ($ORIGIN already
  # covers that), then TheRock's ROCm runtime (libhipblas, librocblas, libamdhip64), then
  # TheRock's LLVM lib (libomp.so), then the SDK core (libamdhip64.so.7), then OpenSSL and
  # stdc++ from nixpkgs.
  runtimeRpath = lib.concatStringsSep ":" [
    "${therockLib.rock.runtime}/lib"
    "${therockLib.rock.runtime}/lib/llvm/lib"
    "${therockLib.rock.core}/_rocm_sdk_core/lib"
    "${openssl.out}/lib"
    "${pkgs.stdenv.cc.cc.lib}/lib"
  ];

  # The published checksum line: "<hex>  valinor-linux-x64-hip.tar.gz". The asset name is the
  # discriminator: a wrong-arch resolve (arm64) names a different basename and fails here.
  assetName = lib.last (lib.splitString "/" pin.url);
in
  stdenv.mkDerivation (finalAttrs: {
    pname = "valinor";
    version = lib.removePrefix "v" pin.tag; # the tag minus the `v`: the release's own name

    # postFixup calls bare `patchelf`, so it must be on the build's PATH.
    nativeBuildInputs = [patchelf];

    src = asset;

    # No unpackPhase: stdenv's default would try to extract the tarball, but we want to verify
    # the checksum first, then unpack ourselves. An explicit phase list replaces the default.
    phases = ["verifyPhase" "unpackPhase" "installPhase" "fixupPhase" "installCheckPhase"];

    # The published .sha256 is pinned by hash like the asset, so it cannot be swapped for one
    # that describes something else. What it catches is the template resolving to the wrong
    # release: this repo publishes an x64 and an arm64 release per version, and the arm64
    # manifest names arm64 assets only, so a wrong-arch resolve finds no line for ours.
    verifyPhase = ''
      runHook preVerify
      bash ${./verify.sh} "$src" ${checksumFile} ${assetName}
      runHook postVerify
    '';

    unpackPhase = ''
      runHook preUnpack
      tar xzf "$src"
      runHook postUnpack
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out
      cp -a . $out/
      runHook postInstall
    '';

    # Bake the runtime setup onto every ELF: the interpreter (upstream hardcodes the FHS
    # /lib64/ld-linux path, which exists on neither a NixOS host nor the build sandbox) and
    # the RUNPATH, so the bundled libraries ($ORIGIN) and TheRock's ROCm runtime resolve with
    # no LD_LIBRARY_PATH at run time. RUNPATH is not inherited by DT_RUNPATH dependencies,
    # hence every ELF, binaries and bundled libs alike.
    postFixup = ''
      interp="$(cat "$NIX_CC/nix-support/dynamic-linker")"
      for f in $(find $out -type f); do
        if [ "$(head -c 4 "$f" | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; then
          echo "patchelf: $f"
          # --set-interpreter only applies to executables; shared libs have no PT_INTERP.
          if patchelf --print-interpreter "$f" >/dev/null 2>&1; then
            patchelf --set-interpreter "$interp" "$f" || echo "DIAG: set-interpreter failed: $f" >&2
          fi
          rp=$(patchelf --print-rpath "$f" 2>/dev/null) || rp=""
          patchelf --set-rpath "''${rp:+$rp:}${runtimeRpath}" "$f" || echo "DIAG: set-rpath failed: $f" >&2
        fi
      done
    '';

    doInstallCheck = true;

    # Never execute the engines here: they probe the card before parsing options, so even
    # --help fails in a device-less sandbox. Prove ELF and library resolution through the
    # loader trace, and prove the layout by checking the expected files exist.
    installCheckPhase = ''
      runHook preInstallCheck

      # The binaries and libraries must exist.
      for f in llama-server valinor-launcher valinor-memd; do
        [ -f "$out/$f" ] || { echo "valinor: $f missing" >&2; exit 1; }
      done
      for f in libggml-base.so.0 libggml-cpu.so.0 libggml-hip.so.0 libggml.so.0 libllama-common.so.0 libllama-server-impl.so libllama.so.0 libmtmd.so.0; do
        [ -f "$out/$f" ] || { echo "valinor: $f missing" >&2; exit 1; }
      done
      # en-fr.bin is the DFlash2/DSpine draft vocab the launcher auto-picks for qwen4exp models
      # (data/draft-vocab/README.md upstream): a release that drops it must fail here, not at runtime.
      [ -f "$out/data/draft-vocab/en-fr.bin" ] || { echo "valinor: data/draft-vocab/en-fr.bin missing" >&2; exit 1; }
      [ -f "$out/VERSION.txt" ] || { echo "valinor: VERSION.txt missing" >&2; exit 1; }

      # The binaries must be ELF.
      for f in llama-server valinor-launcher valinor-memd; do
        if [ "$(head -c 4 "$out/$f" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
          echo "valinor: $f is not an ELF binary" >&2
          exit 1
        fi
      done

      # Library resolution: the loader trace must show no "not found".
      for f in llama-server valinor-launcher valinor-memd; do
        trace="$(LD_TRACE_LOADED_OBJECTS=1 "$out/$f" 2>&1)" || true
        if echo "$trace" | grep -q "not found"; then
          echo "valinor: $f has unresolved libraries:" >&2
          echo "$trace" | grep "not found" >&2
          exit 1
        fi
      done

      runHook postInstallCheck
    '';

    meta = {
      description = "Valinor inference engine (prebuilt HIP release)";
      longDescription = ''
        Valinor is a llama.cpp-based inference engine with HIP GPU support. This package
        ships the prebuilt x64 release asset from the upstream GitHub release, with its
        published checksum verified and its runtime libraries patched to resolve from TheRock's
        ROCm 10.2.0 SDK and nixpkgs.
      '';
      homepage = "https://github.com/chaples55/valinor-llm";
      changelog = "https://github.com/chaples55/valinor-llm/releases/tag/${pin.tag}";
      license = lib.licenses.mit; # adjust if the release names a different license
      mainProgram = "llama-server";
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      platforms = [pinnedAssetPlatform];
    };
  })
