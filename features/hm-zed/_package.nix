{
  stdenv,
  patchelf,
  makeWrapper,
  buildFHSEnv,
  lib,
  pkgs,
  tackPins,
  pinnedAssetPlatform,
  # Runtime library inventory, overridable as one unit (features/hm-brave/_libs.nix pattern).
  runtimeLibs ? import ./_libs.nix,
  # One definition: the names resolve through `pkgs` and the rpath is built from the same
  # list, so the two cannot diverge.
  buildInputs ? lib.attrVals runtimeLibs.libs pkgs,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json. The tag template discovers the
  # release, so `tack update zed` moves it.
  pin = tackPins._meta.zed;

  inherit (pin) version;

  executableName = "zed";

  # FHS Wrapper Definition
  fhsFn = zed-editor:
    buildFHSEnv {
      name = executableName;
      targetPkgs = pkgs: with pkgs; [glibc];
      extraInstallCommands = ''
        ln -s "${zed-editor}/share" "$out/"
      '';
      runScript = "${zed-editor}/bin/${executableName}";

      # Prevent the FHS env from creating a user namespace (required for some GPU drivers)
      unshareUser = false;

      meta =
        zed-editor.meta
        // {
          description = ''
            Wrapped variant of ${zed-editor.pname} which launches in a FHS compatible environment.
            Should allow for easy usage of extensions without nix-specific modifications.
          '';
        };
    };
in
  stdenv.mkDerivation (finalAttrs: let
    # The patchelf contract (one rpath, one interpreter), shared with hm-brave.
    elf =
      (import ../../lib/prebuilt-elf.nix {inherit lib;})
      {inherit stdenv buildInputs;};
  in {
    pname = "zed-editor-bin";
    inherit version;

    nativeBuildInputs = [patchelf makeWrapper];

    # tack unpacks the locked tarball into a store dir whose name is the pin's, so there is no
    # unpackPhase here and no compression assumption to keep in sync with upstream.
    src = tackPins.zed;

    phases = ["installPhase"];

    installPhase = ''
      mkdir -p $out/{bin,libexec,share}

      cp "$src/bin/zed" $out/bin/
      cp "$src/libexec/zed-editor" $out/libexec/
      cp -R "$src/share"/* $out/share/
      # The tarball ships the binaries read-only (555); cp preserves that and patchelf needs
      # write access to rewrite interpreter and rpath.
      chmod u+w "$out/bin/zed" "$out/libexec/zed-editor"

      # Patch both binaries and wrap them with LD_LIBRARY_PATH, identically. The contract
      # lives in lib/prebuilt-elf.nix.
      rpath="${elf.rpath}"
      linker="${elf.linker}"
      for f in "$out/bin/zed" "$out/libexec/zed-editor"; do
        patchelf --set-interpreter "$linker" --set-rpath "$rpath" "$f"
        wrapProgram "$f" --prefix LD_LIBRARY_PATH ":" "$rpath"
      done
    '';

    passthru = {
      # Expose FHS wrappers
      fhs = fhsFn finalAttrs.finalPackage;
      noFHS = finalAttrs.finalPackage;
    };

    meta = with lib; {
      description = "High-performance, multiplayer code editor from the creators of Atom and Tree-sitter";
      homepage = "https://zed.dev";
      changelog = "https://github.com/zed-industries/zed/releases/tag/v${finalAttrs.version}";
      mainProgram = executableName;
      license = licenses.gpl3Only;
      platforms = [pinnedAssetPlatform];
    };
  })
