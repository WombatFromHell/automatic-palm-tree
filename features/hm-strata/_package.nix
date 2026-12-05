# 'hm-strata's engine: PolyStrata's own linux x64 HIP release asset, not a build. The artifact ships the
# engine beside the ROCm libraries it loads (rocm/lib, plus the gfx1200/gfx1201 code objects and the
# hipBLASLt tuning tables), so nothing here compiles and no nixpkgs ROCm package is needed -- the
# bundle's own rocm/lib is the runtime closure.
{
  lib,
  stdenv,
  patchelf,
  makeWrapper,
  glibc,
  libgcc,
  tackPins,
  pinnedAssetPlatform,
}: let
  # The pin lives in .tack/pins.toml and pins.lock.json. Its asset name carries the HIP build's src
  # hash, which the release tag does not, so the url is literal: `tack update strata` cannot discover an
  # asset name it cannot derive, and bumping it is a hand edit. The tag in that url is this version.
  pin = tackPins._meta.strata;

  # `builtins.match`, not `lib.match`: the latter returns the whole match, not the captured groups.
  version = lib.strings.removePrefix "v" (builtins.head (builtins.match ".*/releases/download/([^/]+)/.*" pin.url));

  # Only the loader needs fixing. The shipped RUNPATH names the packager's machine ("/rocm/lib" plus a
  # venv under /tmp), and the interpreter is /lib64/ld-linux-x86-64.so.2, a host symlink rather than a
  # store path. The bundle's .so files keep their own "$ORIGIN" runpath, so they resolve each other
  # beside themselves; LD_LIBRARY_PATH is process-wide, so it also carries libc, libstdc++ and libgcc,
  # the only libraries rocm/lib/SYSTEM-LIBS.txt names outside the bundle. This nixpkgs ships those apart
  # from the compiler: libc is `glibc`, and libstdc++/libgcc are the `lib` output of `libgcc` (`libcxx`
  # here is LLVM's libc++, not libstdc++). Nothing compiles, so they are runtime libraries only -- no
  # buildInputs.
  libs = "$out/bin/rocm/lib:${lib.makeLibraryPath [glibc libgcc.lib]}";
in
  stdenv.mkDerivation (finalAttrs: {
    pname = "strata";
    inherit version;

    # tack keeps this download as one file (`unpack = "file"` in .tack/pins.toml): its tarball unpack
    # expects a directory named after the pin, and this archive has its contents at the root instead.
    # So the tarball is extracted by the install phase below, not by an unpackPhase.
    src = tackPins.strata;

    nativeBuildInputs = [patchelf makeWrapper];

    phases = ["installPhase" "fixupPhase" "installCheckPhase"];

    # The archive's layout is the runtime contract, not a staging dir: BUILD.json names "rocm/lib" as a
    # path beside the binary, and the engine reads <dir of the executable>/tuning/<arch>-hipblaslt-<ver>.txt.
    # So it is extracted straight into the output beside the executable, never rearranged into lib/, and
    # there is no second copy of a gigabyte.
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin"
      tar xf "$src" -C "$out/bin"
      # The release names the binary strata-poly; ./_server.nix hands STRATA_ENGINE as bin/strata.
      ln -s strata-poly "$out/bin/strata"
      runHook postInstall
    '';

    fixupPhase = ''
      runHook preFixup
      patchelf --set-interpreter "$(cat "$NIX_CC/nix-support/dynamic-linker")" "$out/bin/strata-poly"
      wrapProgram "$out/bin/strata-poly" --prefix LD_LIBRARY_PATH : "${libs}"
      runHook postFixup
    '';

    # The offline proof of the bundle, in a sandbox with no GPU: --help prints usage and exits before any
    # device is opened, so a run of it only proves the loader resolved the libraries -- which is exactly
    # what the shipped RUNPATH cannot do here. --help is a usage path, so it exits 2 rather than 0;
    # the proof is that the loader got as far as printing usage, since a library the binary cannot
    # find dies at the dynamic linker (exit 127) and never prints it.
    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck
      grep -q LD_LIBRARY_PATH "$out/bin/strata-poly" || {
        echo "strata: no library wrapper on the engine"; exit 1;
      }
      code=0
      helpText="$("$out/bin/strata-poly" --help 2>&1)" || code=$?
      [ "$code" -le 2 ] || {
        echo "strata: --help exited $code, the engine cannot load its libraries"; exit 1;
      }
      grep -q "usage: strata-poly" <<<"$helpText" || {
        echo "strata: --help printed no usage"; exit 1;
      }
      for f in rocm/lib/libhipblas.so.3 rocm/lib/librocblas.so.5 BUILD.json tuning; do
        [ -e "$out/bin/$f" ] || { echo "strata: $f is missing from the bundle"; exit 1; }
      done
      runHook postInstallCheck
    '';

    meta = {
      description = "PolyStrata inference engine: the linux x64 HIP build for RDNA4 (gfx1200, gfx1201), shipped with its own ROCm libraries";
      homepage = "https://github.com/simplexai-labs/PolyStrata";
      changelog = "https://github.com/simplexai-labs/PolyStrata/releases/tag/v${version}";
      mainProgram = "strata-poly";
      license = lib.licenses.mit;
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      platforms = [pinnedAssetPlatform];
    };
  })
