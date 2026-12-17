# hm-polystrata's engine package, all in this file: the prebuilt strata-poly release asset tack
# pins (polystrata-engine: linux x64 HIP RDNA4, gfx1200+gfx1201, ROCm 10.2 runtime bundled in
# rocm/lib), and the Terminal tree from the release's own tag (polystrata-terminal) that serves it
# on a nix Python. Nothing compiles here: the tarball is extracted, its loader pointed at nix's,
# and the two pins are bumped by hand together -- the asset name carries the release's src hash,
# which no tag derives, so `tack update` cannot discover it (see .tack/pins.toml).
#
# The layout the release ships, kept as-is under $out/bin:
#   bin/strata-poly      the engine (RUNPATH $ORIGIN:$ORIGIN/rocm/lib)
#   bin/rocm/lib/        the bundled ROCm 10.2 runtime
#   bin/tuning/          hipBLASLt tables, e.g. gfx1201-hipblaslt-100500.txt
#   bin/profiles/        e.g. qwen4exp-40x256.prof
# and beside them:
#   bin/polystrata-cli   serve/server.py on a nix Python (one exec, no subcommand)
#   src/terminal tools/  the tree a run reads; docs/, engine/ and app/ are never opened at run time
{
  lib,
  pkgs,
  stdenv,
  tackPins,
}: let
  pin = tackPins._meta.polystrata-engine;
  # The asset url is the only place the version lives: ".../releases/download/<tag>/<asset>". The
  # tag carries a `v`; the asset name's trailing hash names the release's src, not a git rev.
  version = builtins.head (builtins.match "https://github\\.com/simplexai-labs/PolyStrata/releases/download/v([^/]+)/.*" pin.url);
  # What terminal/strata.py's preflight names (SERVER_PACKAGES): everything `serve` imports.
  python = pkgs.python3.withPackages (ps: [
    ps.jinja2
    ps.pyyaml
    ps.regex
    ps.psutil
    ps.requests
    ps.numpy
    ps.pillow
  ]);
in
stdenv.mkDerivation (finalAttrs: {
  pname = "polystrata";
  inherit version;

  # The tarball itself (the pin's unpack = "file"): installPhase extracts it, so bin/, rocm/lib,
  # tuning/ and profiles/ keep the layout the release ships.
  src = tackPins.polystrata-engine;

  nativeBuildInputs = [pkgs.patchelf pkgs.makeWrapper];

  phases = ["installPhase" "fixupPhase" "installCheckPhase"];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin
    tar xf "$src" -C "$out/bin"
    chmod +x "$out/bin/strata-poly"

    # The Terminal at the release's own tag. A copy, not a symlink: it has to live inside this
    # output so a run config's relative data/ path resolves against it (polystrata-server.sh
    # rewrites one to bin/../src).
    mkdir -p "$out/src"
    cp -R "${tackPins.polystrata-terminal}/terminal" "${tackPins.polystrata-terminal}/tools" "$out/src/"

    # The Terminal entry point: serve/server.py carries its own __main__, so the shim is one exec.
    # The interpreter and the script path are both baked in: `$out` exists only inside a build, so
    # a runtime call would open `/src/terminal/serve/server.py` and fail.
    cat >"$out/bin/polystrata-cli" <<EOF
    #!/bin/sh
    exec "${python}/bin/python3" "$out/src/terminal/serve/server.py" "\$@"
    EOF
    chmod 755 "$out/bin/polystrata-cli"
    runHook postInstall
  '';

  fixupPhase = ''
    runHook preFixup
    # The asset's interpreter is a distro path (/lib64/ld-linux-x86-64.so.2) and its NEEDED libs
    # (libc, libstdc++, libgcc_s) live at no stock nix path: the loader becomes nix's own and the
    # wrap hands it the store's. rocm/lib joins LD_LIBRARY_PATH beside the RUNPATH's $ORIGIN entry,
    # the way the first nix packaging of this asset did it.
    patchelf --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" "$out/bin/strata-poly"
    wrapProgram "$out/bin/strata-poly" \
      --prefix LD_LIBRARY_PATH : "$out/bin/rocm/lib:${lib.makeLibraryPath [pkgs.glibc pkgs.libgcc.lib]}"
    runHook postFixup
  '';

  doInstallCheck = true;

  # Never execute the engine with a model: there is no GPU in the sandbox. strata-poly parses
  # options before it probes a card, so --help comes back without one and its usage line is the
  # proof the interpreter, RUNPATH and bundled libs resolve (a broken loader prints nothing). The
  # Terminal's imports are proved by running its help, which imports serve.server on the baked
  # interpreter. STRATA_HIP_WMMA=0 at run time is the caller's environment, not a build flag.
  installCheckPhase = ''
    runHook preInstallCheck
    if [ "$(head -c 4 "$out/bin/strata-poly" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
      echo "strata-poly: not an ELF binary" >&2
      exit 1
    fi
    for f in rocm/lib/libhipblas.so.3 rocm/lib/librocblas.so.5 rocm/lib/libamdhip64.so.7 \
             tuning/gfx1201-hipblaslt-100500.txt profiles/qwen4exp-40x256.prof BUILD.json; do
      [ -e "$out/bin/$f" ] || { echo "strata-poly: release file missing: $f" >&2; exit 1; }
    done
    help=$("$out/bin/strata-poly" --help 2>&1) || true
    case "$help" in
      *[Uu]sage*) ;;
      *) echo "strata-poly: --help printed no usage (loader broken?)" >&2; echo "$help" >&2; exit 1 ;;
    esac
    "$out/bin/polystrata-cli" --help >/dev/null
    # The shim must carry the absolute script path: a literal `$out` works inside this build
    # and fails everywhere else.
    grep -q "/nix/store/.*/src/terminal/serve/server.py" "$out/bin/polystrata-cli" \
      || { echo "polystrata-cli: script path is not baked" >&2; exit 1; }
    runHook postInstallCheck
  '';

  meta = {
    description = "PolyStrata inference engine for AMD RDNA4 (strata-poly, prebuilt HIP release asset)";
    homepage = "https://github.com/simplexai-labs/PolyStrata";
    mainProgram = "polystrata-cli";
    license = lib.licenses.mit;
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    platforms = ["x86_64-linux"];
  };
})