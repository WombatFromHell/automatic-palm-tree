# 'hm-llama's llama.cpp derivation on the Vulkan path: nixpkgs' own llama-cpp recipe with
# `vulkanSupport` turned on (what `llama-cpp-vulkan` in nixpkgs is), built from the `llama` tack pin
# instead of nixpkgs' GitHub fetch, so the tree is the rev `tack update llama` moves. The flags are
# upstream's own `.devops/vulkan.Dockerfile`: no native (-march=native makes the build
# non-deterministic), backends as dlopen()ed libraries, every CPU ISA variant compiled so dispatch
# picks one at runtime, Vulkan on.
#
# The chat UI is built in this same tree, the way the Dockerfile's `web` stage does: npm builds
# ui/apps/chat, cmake then embeds the resulting dist/ as pre-built assets (ui-assets.cmake priority
# 1), so no LLAMA_BUILD_UI and no Hugging Face download at build time.
#
# shortcut: the HIP derivation this feature shipped before (_rocm_package.nix, archive: commit
# 811ead4) was deleted as dead code; if the ROCm route returns, the `llama-rdna` pin is still in
# .tack (orphaned until then). hm-strata's engine carries the ROCm side meanwhile.
{
  lib,
  llama-cpp,
  pkgs,
  ccacheLib,
  tackPins,
}: let
  # Upstream reads these from git, which the pin's tarball does not ship. They are informational:
  # `llama-server --version`, `/props` and the web UI. Both name the pin -- buildNumber is
  # `git rev-list --count` at it, so it moves with the pin.
  buildNumber = "12969";
  buildCommit = "74e7f4465";
  # The libs llama.cpp's Vulkan backend needs at runtime: nix's driver link carries the ICD, but the
  # Mesa driver behind it lives in the host dirs, which nix's loader does not search.
  driverPath = "${pkgs.addDriverRunpath.driverLink}/lib:/usr/lib64:/usr/lib";
in
  (llama-cpp.override {vulkanSupport = true;}).overrideAttrs (_final: _prev: {
    src = tackPins.llama;

    # One bucket for the whole feature; the guard warns instead of failing when root has not made it.
    env = (_prev.env or {}) // ccacheLib.env "llama";

    # nixpkgs builds the UI from ui/lib/ui at its own rev; at this one the app is ui/apps/chat, with
    # its own package-lock.json. npmDepsHash is that app's dependency tree.
    npmRoot = "ui/apps/chat";
    npmDepsHash = "sha256-ogXf1Ay3TnCLbkMcXVHdZhxL3PzJdlMT+RyXpcy/Qrw=";

    # nixpkgs' preConfigure hardcodes its own build number, so the whole phase is restated with the
    # pin's. No publint substitute: ui/apps/chat's build script does not run publint.
    preConfigure = ''
      ${ccacheLib.cacheDir "llama"}
      pushd ${_final.npmRoot}
      LLAMA_BUILD_NUMBER=${buildNumber} npm run build
      popd
    '';

    # nixpkgs' checkPhase runs llama.cpp's own ctest suite, and some of its tests download a model;
    # the build sandbox has no network.
    doCheck = false;

    # nixpkgs' LLAMA_BUILD_NUMBER/COMMIT describe its own source, not this tree, and cmake's last
    # -D wins only silently -- so the stale pair is filtered out and the pin's pair restated.
    cmakeFlags =
      lib.filter
      (f: ! lib.hasPrefix "-DLLAMA_BUILD_NUMBER" (toString f) && ! lib.hasPrefix "-DLLAMA_BUILD_COMMIT" (toString f))
      _prev.cmakeFlags
      ++ [
        (lib.cmakeFeature "LLAMA_BUILD_NUMBER" buildNumber)
        (lib.cmakeFeature "LLAMA_BUILD_COMMIT" buildCommit)
      ]
      ++ ccacheLib.cmakeFeatures;

    # llama.cpp's recipe does not pull in the wrapper hook, so wrapProgram is not defined without
    # it; ccache itself is the launcher the cmake features name, so it has to be on the build's PATH.
    nativeBuildInputs = _prev.nativeBuildInputs ++ [pkgs.unstable.makeWrapper pkgs.ccache];

    # Every executable llama.cpp installs needs that driver path. LD_LIBRARY_PATH is process-wide, so
    # the executables carry it for the backends they dlopen() -- llama.cpp installs those .so files in
    # bin/ next to the binaries, and wrapping one would replace the ELF with a shell script the loader
    # cannot open.
    postFixup = ''
      for f in "$out"/bin/*; do
        case "$f" in *.so) continue ;; esac
        wrapProgram "$f" --prefix LD_LIBRARY_PATH : "${driverPath}"
      done
    '';

    # The offline proof of this build: the binary names the pin's commit, and the Vulkan backend
    # library it dlopen()s is in the output. The UI is in the binary, so there is no dist/ to check.
    installCheckPhase = ''
      runHook preInstallCheck
      "$out/bin/llama-server" --version | grep -q "${buildCommit}" || {
        echo "llama: build info does not name ${buildCommit}"; exit 1;
      }
      # The backend must stay an ELF library: llama.cpp dlopen()s it, and a wrapped .so is a shell
      # script the loader cannot open, which reads as "no devices" rather than a build failure.
      head -c 4 "$out/bin/libggml-vulkan.so" | od -An -tx1 | tr -d ' \n' | grep -q '^7f454c46$' || {
        echo "llama: the Vulkan backend is not an ELF library"; exit 1;
      }
      # The wrapper is the offline proof the driver path is baked into the binaries rather than set by
      # whoever runs them.
      grep -q LD_LIBRARY_PATH "$out/bin/llama-server" || {
        echo "llama: no driver wrapper on the server"; exit 1;
      }
      runHook postInstallCheck
    '';
  })
