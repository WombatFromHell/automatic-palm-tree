{
  lib,
  stdenv,
  bash,
  makeWrapper,
  python3,
  tackPins,
  pinnedAssetPlatform,
}: let
  # A release asset rather than a source tree: tack's tag template names the release and its
  # sha256 is the tarball it fetched, so url plus hash is the whole identity of what ships.
  pin = tackPins._meta.dsh;

  # The asset's exact basename, taken off the pin's url and not built from the version: tack's
  # {version} placeholder matches numbers only, so this prerelease tag is captured by named
  # placeholders and the recorded version need not carry the whole string.
  asset = lib.last (lib.splitString "/" pin.url);
in
  # DeepSeek Harness ships no Linux binary upstream, so this pins the community release tarball
  # and unpacks it: an Electron AppDir, copied whole into the store. Nothing compiles and nothing
  # is patchelf'd -- the binary's libraries resolve from the store at runtime -- and the only
  # thing injected is GPU drivers, by the nixGL wrapper the home module applies (see ./home.nix).
  stdenv.mkDerivation {
    pname = "deepseek-harness";
    # The tag minus its `v`: the release's own name for the version it carries.
    version = lib.removePrefix "v" pin.tag;
    src = tackPins.dsh;

    # The release's own SHA256SUMS.txt, pinned beside the asset, checked before the copy: a
    # template that resolved to the other release -- or to the arm64 one, whose manifest names
    # different assets -- fails here. Both arguments are store paths; this fetches nothing.
    phases = ["verifyPhase" "unpackPhase" "installPhase"];
    verifyPhase = ''
      bash ${./verify.sh} "$src" ${tackPins.dsh-checksums} ${asset}
    '';

    nativeBuildInputs = [bash makeWrapper python3];

    # stdenv dumps its environment to $NIX_BUILD_TOP/env-vars and the copy below takes the whole
    # build dir: NIX_BUILD_CORES differs per machine, so the leak would break substituters.
    noDumpEnvVars = true;

    # The tarball's only top directory is the AppDir, named for the release: stripped so the copy
    # below carries no name that moves with every version.
    unpackPhase = ''tar xf "$src" --strip-components=1'';

    installPhase = ''
            # Linux has no tray (win32-only) or dock way back from hide-on-close, so closing
            # would strand the app invisible: let the window really close and the existing
            # window-all-closed handler quit. The script fails the build if a release moves
            # the anchor -- re-verify the new main.js, don't drop the patch.
            chmod u+w resources/app.asar
            python3 ${./patch_asar.py} resources/app.asar
            mkdir -p $out
            cp -a ./. $out/
            # The launcher has to stay beside resources/, *.pak and locales/: Electron finds them
            # relative to its own path, so $out/bin holds a wrapper that execs it in place rather than
            # a moved copy. A rename upstream fails this line, not the first launch.
            test -x $out/deepseek-harness
            mkdir -p $out/bin
            makeWrapper $out/deepseek-harness $out/bin/deepseek-harness

            # The release's AppDir carries no .desktop -- its installer writes one -- so the entry is
            # written here in that installer's shape: Icon names the icon rather than carrying a store
            # path, and the icon is copied from the AppDir's own resources/, which keeps its copy for
            # Electron's runtime use. Both land where the desktop search paths look.
            mkdir -p $out/share/applications $out/share/icons/hicolor/512x512/apps
            cat > $out/share/applications/deepseek-harness.desktop <<'desktop'
      [Desktop Entry]
      Type=Application
      Name=DeepSeek Harness
      Comment=DeepSeek Harness desktop client
      Exec=deepseek-harness %U
      Icon=deepseek-harness
      Terminal=false
      Categories=Development;
      StartupNotify=true
      StartupWMClass=dsh-desktop
      MimeType=x-scheme-handler/dsh;
      desktop
            install -Dm644 $out/resources/icon.png $out/share/icons/hicolor/512x512/apps/deepseek-harness.png

            # The AppDir bundles a headless CLI launcher under resources/. It resolves its own $0
            # through symlinks and derives everything from its own location, so a relative symlink in
            # bin/ keeps the whole chain $out-relative; `dsh` reaches PATH through the same
            # home.packages entry as the desktop app.
            ln -s ../resources/runtime/cli/bin/dsh $out/bin/dsh
    '';

    meta = {
      description = "AI agent harness with a plugin-based architecture";
      longDescription = ''
        DeepSeek Harness is an AI agent harness with a plugin-based architecture. Upstream ships
        no Linux binary; this packages the community release tarball rather than building one.
      '';
      homepage = "https://github.com/deepseek-ai/deepseek-harness";
      downloadPage = "https://github.com/butterpurse-dot/deepseek-harness-linux/releases";
      changelog = "https://github.com/butterpurse-dot/deepseek-harness-linux/releases";
      license = lib.licenses.mit;
      mainProgram = "deepseek-harness";
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      platforms = [pinnedAssetPlatform];
    };
  }
