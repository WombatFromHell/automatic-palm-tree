# A pinned upstream release that ships a ready-to-run binary: nothing here compiles. The derivation
# copies the asset tack pinned and proves the copy runs, so a caller states only what differs —
# where the executable sits inside the pin, what ships beside it, and what the check needs.
#
# `pin` and `src` are passed in rather than looked up by name, so a caller hands whatever its pin
# record is (tests/pinned-release.nix drives this with a stub record, no package-set overlay).
{
  lib,
  stdenv,
  pin,
  src,
  pname,
  binary,
  mainProgram,
  description,
  homepage,
  license,
  extraInstall ? "",
  extraCheck ? "",
  # How the binary stamps its release. Upstream conventions differ: `ank` and `xxl` print it on
  # `--version`, pig prints it only on the `version` subcommand (`pig --version` is the Pi version
  # pig follows, not the release the pin names). A caller states it; assets that stamp on
  # `--version` keep the default.
  versionArgs ? "--version",
  # The asset url names an architecture, so the caller states the system the asset was published
  # for; that is what makes nixpkgs refuse a mismatched host rather than build a foreign binary.
  systems ? [stdenv.hostPlatform.system],
}:
stdenv.mkDerivation {
  inherit pname src;
  # The store path is named for the version the pin's tag names.
  inherit (pin) version;

  # tack unpacks the locked asset into a store path, so there is no unpackPhase here and no
  # compression assumption to keep in sync with upstream. An explicit phase list replaces stdenv's
  # default one, so the install check below only runs because it is named here.
  phases = ["installPhase" "installCheckPhase"];
  # A prebuilt binary carries its own symbols and BuildID; strip has nothing to gain.
  dontStrip = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out/bin
    # The pinned store path is read-only; cp reads it fine and the copy must be executable.
    cp "${binary}" "$out/bin/${mainProgram}"
    chmod +x "$out/bin/${mainProgram}"
    ${extraInstall}

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    ${extraCheck}
    # Nothing here compiled the asset, so the stamp the binary prints is the whole proof that the
    # bytes fetched are the ones the tag names. The stamp command is the one the caller named, since
    # an asset that answers on a subcommand would otherwise be checked with a flag it ignores.
    "$out/bin/${mainProgram}" ${versionArgs} | grep -q "${pin.version}"

    runHook postInstallCheck
  '';

  meta = {
    # This helper only ever wraps a release asset tack fetched: nothing here is compiled, so the
    # provenance is the binary itself rather than source built by a toolchain.
    sourceProvenance = [lib.sourceTypes.binaryNativeCode];
    inherit description homepage license mainProgram;
    # The release page the pin's tag names, beside the homepage the caller states.
    changelog = "${homepage}/releases/tag/${pin.tag}";
    platforms = systems;
  };
}
