# A pinned upstream release that ships as a .deb: nothing here compiles. dpkg-deb unpacks the
# asset, the ELF is rewritten through lib/prebuilt-elf.nix (a prebuilt binary cannot find the
# host's interpreter or libraries), the runtime payload installs beside the binary, and every
# exposed name is a makeWrapper around the one real binary carrying the env the caller declares.
# The install check proves the copy runs, so a caller states only what differs — where the
# binary and runtime sit inside the deb, what the wrappers carry, and what the check needs.
#
# `pin` and `src` are passed in rather than looked up by name (the pinned-release.nix contract):
# version comes from the pin record and from nowhere else (ADR-9076), and tests/pinned-deb.nix
# drives the helper with a stub record over a stub .deb.
{
  lib,
  stdenv,
  dpkg,
  patchelf,
  makeWrapper,
  pin,
  src,
  pname,
  # Paths inside the deb's tree, relative to the unpack root — the deb is a container, so the
  # caller names where things sit in it.
  binary,
  # Every name the package exposes; all of them wrap the one real binary. mainProgram is the
  # one the meta promises and the check runs.
  names,
  mainProgram,
  # The runtime payload, when the deb carries one: installed beside the binary, so the
  # binary's own exe-relative lookup finds it and wrappers can point at it by env.
  runtime ? null,
  # Env every wrapper carries, e.g. { MITOS_RUNTIME = "$out/lib/mitos/runtime"; }. The values
  # are shell text expanded at build time, so $out names this package's own store path.
  env ? {},
  # Libraries the real binary links or dlopens beyond the compiler's own (the rpath).
  buildInputs ? [],
  description,
  homepage,
  license,
  extraInstall ? "",
  extraCheck ? "",
  # How the binary stamps its release; assets that stamp on `--version` keep the default.
  versionArgs ? "--version",
  # The asset url names an architecture, so the caller states the system it was published for.
  systems ? [stdenv.hostPlatform.system],
}: let
  # The patchelf contract (one rpath, one interpreter), shared with hm-brave and hm-zed.
  elf = (import ../../lib/prebuilt-elf.nix {inherit lib;}) {inherit stdenv buildInputs;};
in
  stdenv.mkDerivation {
    inherit pname src;
    # The store path is named for the version the pin's tag names.
    inherit (pin) version;

    nativeBuildInputs = [
      dpkg
      patchelf
      makeWrapper
    ];

    # An explicit phase list replaces stdenv's default one, so the install check below only runs
    # because it is named here. A prebuilt binary carries its own symbols and BuildID; strip has
    # nothing to gain.
    phases = [
      "unpackPhase"
      "installPhase"
      "installCheckPhase"
    ];
    dontStrip = true;

    unpackPhase = ''
      runHook preUnpack
      # dpkg-deb reads whatever compression upstream ships; the tarfile goes to tar ourselves,
      # with permissions dropped (the features/hm-brave contract: a nixbld builder cannot keep
      # setuid bits, and -p would fail the whole extraction).
      ${dpkg}/bin/dpkg-deb --fsys-tarfile "$src" | tar xf - --no-same-permissions --no-same-owner
      runHook postUnpack
    '';

    installPhase = ''
      runHook preInstall

      mkdir -p "$out/bin" "$out/lib/${pname}"
      # The real binary keeps its own name under lib; every exposed name wraps it.
      cp "${binary}" "$out/lib/${pname}/${lib.baseNameOf binary}"
      ${lib.optionalString (runtime != null) ''cp -R "${runtime}" "$out/lib/${pname}/${lib.baseNameOf runtime}"''}

      # Executables need the interpreter as well as the rpath. The deb points at /lib64/ld-...
      # which only exists as a host symlink; the pinned cc's linker is what ships.
      patchelf --set-interpreter "${elf.linker}" --set-rpath "${elf.rpath}" \
        "$out/lib/${pname}/${lib.baseNameOf binary}"

      # Grammar .so files in the runtime tree may link against libstdc++ and need the same rpath
      # as the binary, otherwise dlopen resolves against the system libs and fails.
      ${lib.optionalString (runtime != null) ''
        find "$out/lib/${pname}/${lib.baseNameOf runtime}" -name '*.so' -exec \
          patchelf --set-rpath "${elf.rpath}" {} \;
      ''}

      for name in ${lib.concatStringsSep " " names}; do
        makeWrapper "$out/lib/${pname}/${lib.baseNameOf binary}" "$out/bin/$name" \
          ${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "--set ${k} ${v}") env)}
      done
      ${extraInstall}

      runHook postInstall
    '';

    doInstallCheck = true;
    installCheckPhase = ''
      runHook preInstallCheck

      ${extraCheck}
      # Nothing here compiled the asset, so the stamp the binary prints is the whole proof that
      # the bytes fetched are the ones the tag names.
      "$out/bin/${mainProgram}" ${versionArgs} | grep -q "${pin.version}"

      runHook postInstallCheck
    '';

    meta = {
      # This helper only ever wraps a release asset tack fetched: nothing here is compiled, so
      # the provenance is the binary itself rather than source built by a toolchain.
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      inherit description homepage license mainProgram;
      # The release page the pin's tag names, beside the homepage the caller states.
      changelog = "${homepage}/releases/tag/${pin.tag}";
      platforms = systems;
    };
  }
