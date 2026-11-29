{
  stdenv,
  patchelf,
  glib,
  makeWrapper,
  libbsd,
  libX11,
  libXau,
  libxcb,
  libXdmcp,
  libxkbcommon,
  zlib,
  alsa-lib,
  wayland,
  vulkan-loader,
  buildFHSEnv,
  lib,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json. The tag template discovers the
  # release, so `tack update zed` moves it (metadata.json's strategy "semver" said the same).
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
  stdenv.mkDerivation (finalAttrs: {
    pname = "zed-editor-bin";
    inherit version;

    nativeBuildInputs = [patchelf makeWrapper];
    buildInputs = [
      glib
      libbsd
      libX11
      libXau
      libxcb
      libXdmcp
      libxkbcommon
      zlib
      alsa-lib
      wayland
      vulkan-loader
    ];

    # tack unpacks the locked tarball into a store dir whose name is the pin's, so there is no
    # unpackPhase here and no compression assumption to keep in sync with upstream.
    src = tackPins.zed;

    phases = ["installPhase"];


    installPhase = ''
      mkdir -p $out/{bin,libexec,share}

      cp "$src/bin/zed" $out/bin/
      cp "$src/libexec/zed-editor" $out/libexec/
      cp -R "$src/share"/* $out/share/

      # Patch both binaries and wrap them with LD_LIBRARY_PATH, identically
      rpath="${lib.makeLibraryPath ([stdenv.cc.cc] ++ finalAttrs.buildInputs)}"
      linker="$(cat $NIX_CC/nix-support/dynamic-linker)"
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
      # The pinned asset is the x86_64 release, the only system this flake's hosts run.
      platforms = ["x86_64-linux"];
    };
  })
