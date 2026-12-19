# hm-caldera's engine package, all in this file: the pinned Caldera tree (tack pin `caldera`,
# github:yassinsolim/caldera ref main, frozen) compiled for AMD RDNA against TheRock's ROCm SDK
# (tack pin `therock-nixos`), plus the Python server tree and the expert profiles it reads at run
# time. No pin flake is imported: the SDK comes from the pin's own lib, so the whole derivation
# stands on this repo's pins. A repo-side fix would go through `tack patch add caldera <file>`;
# none is needed today, so the pin's tree is used raw.
#
# Qwen4-only by design: BASALT_MODELS=qwen4exp is the host's only pack family (Qwen4-35B-A3B);
# cmake requires the option, and that id is what its kernels compile for.
#
#   bin/basalt          the engine; `basalt serve` execs `python -m serve.server --engine-bin self`
#   bin/caldera-serve   basalt serve on a nix Python (the interpreter baked in, --python passed)
#   serve/              the Python server tree; `basalt serve` cds to the directory above its own
#                       binary and imports serve.server from there, so it must sit at $out/serve
#   data/profiles/      expert profiles (e.g. qwen4exp-40x256.prof) a run config may name
{
  lib,
  pkgs,
  stdenv,
  tackPins,
  gpuTargets,
  ccacheLib,
}: let
  # TheRock named on purpose: it is the SDK hm-strata already builds against, with a hash per gfx
  # arch. mkTheRock throws when a version or an arch has no hash, so an unsupported card fails at
  # eval rather than in the compiler.
  rock = (import "${tackPins.therock-nixos}/lib" {inherit lib;}).mkTheRock {
    inherit pkgs;
    gfx = gpuTargets;
    version = "10.2.0";
  };

  # TheRock is self-contained: hipcc, headers and the BLAS libs all live under ${rock.sdk}, so no
  # per-package -I flags and one --rocm-path. caldera's CMakeLists does find_package(hip REQUIRED)
  # and locates the ROCm root from CMAKE_HIP_COMPILER, the same way Strata's does.
  hipFlags = builtins.concatStringsSep " " [
    "-DCMAKE_HIP_COMPILER=${rock.sdk}/lib/llvm/bin/clang++"
    "-DCMAKE_HIP_COMPILER_ROCM_ROOT=${rock.sdk}"
    "-DCMAKE_PREFIX_PATH=${rock.sdk}"
    "-DCMAKE_HIP_FLAGS='--rocm-path=${rock.sdk} --rocm-device-lib-path=${rock.sdk}/lib/llvm/amdgcn/bitcode'"
  ];

  # README.md's build command, corrected where it disagrees with CMakeLists.txt: the README's
  # -DAMDGPU_TARGETS is not read by this tree (grep finds no such option); cmake takes the arches
  # as CMAKE_HIP_ARCHITECTURES. BASALT_MODELS is required at configure (docs/building.md) and
  # qwen4exp is the only family this feature serves. The build fetches nothing: ggml/llama.cpp
  # parts are vendored under src/ and include/basalt/ggml/.
  commonDefs = builtins.concatStringsSep " " [
    "-DCMAKE_BUILD_TYPE=Release"
    "-DBASALT_BACKEND=HIP"
    "-DBASALT_MODELS=qwen4exp"
    "-DCMAKE_HIP_ARCHITECTURES='${builtins.concatStringsSep ";" gpuTargets}'"
  ];

  # requirements.txt, pinned there: everything `serve` imports. markupsafe rides with jinja2.
  python = pkgs.python3.withPackages (ps: [
    ps.numpy
    ps.jinja2
    ps.pyyaml
    ps.regex
    ps.tqdm
    ps.psutil
    ps.pillow
    ps.pypdf
  ]);

  engine = stdenv.mkDerivation (finalAttrs: {
    pname = "caldera";
    version = "unstable";
    src = tackPins.caldera; # the pinned tree as-is; cmake's root is the repo top

    nativeBuildInputs = [
      pkgs.cmake
      pkgs.ninja
      pkgs.patchelf
      pkgs.ccache
    ];

    env =
      {
        HIP_PLATFORM = "amd";
        HIP_COMPILER = "clang";
        HIP_RUNTIME = "rocclr";
        ROCM_PATH = "${rock.sdk}";
        HIP_PATH = "${rock.sdk}";
      }
      // ccacheLib.env "caldera";

    # cmake -S . is the repo's own entry point (README.md); stdenv's configure would guess wrong.
    dontUseCmakeConfigure = true;

    configurePhase = ''
      runHook preConfigure
      ${ccacheLib.cacheDir "caldera"}
      cmake -G Ninja -S . -B build ${commonDefs} ${hipFlags} ${ccacheLib.hipLaunchers}
      runHook postConfigure
    '';

    # Only the `basalt` target: serve needs the engine binary alone, not bench or device probes.
    buildPhase = ''
      runHook preBuild
      cmake --build build -j $NIX_BUILD_CORES --target basalt
      ccache -s | tail -n 6 || true
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p $out/bin
      # basalt_ship_to_bin() puts the binary at <source>/bin (cmake/platform.cmake), not build/bin.
      install -Dm755 bin/basalt $out/bin/basalt

      # The server tree and the expert profiles, at the layout `basalt serve` expects: it cds to
      # the directory above its own binary ($out) and runs `python -m serve.server`, so serve/
      # must be importable from there. serve/ also imports tools/model_file.py and tools/tokenizer.py
      # through a repo-root-relative sys.path insert, so those two land at $out/tools/. docs/ and
      # the engine's own sources are never opened at run time.
      cp -R "$src/serve" "$src/data" "$out/"
      install -Dm644 "$src/tools/model_file.py" "$src/tools/tokenizer.py" -t "$out/tools/"

      # The entry point: basalt serve takes --python, so the interpreter is baked here and the
      # binary stays a plain ELF. `$out` exists only inside a build, so the path must be literal.
      cat >"$out/bin/caldera-serve" <<EOF
      #!/bin/sh
      exec "$out/bin/basalt" serve --python "${python}/bin/python3" "\$@"
      EOF
      chmod 755 "$out/bin/caldera-serve"
      runHook postInstall
    '';

    # Bake TheRock's runtime onto RUNPATH so the engine finds libamdhip64/rocblas/hipblaslt with
    # no LD_LIBRARY_PATH. installCheck runs after fixup, so its loader trace sees this.
    postFixup = ''
      patchelf --add-rpath ${rock.runtime}/lib "$out/bin/basalt"
    '';

    doInstallCheck = true;

    # Never execute the engine with a model: it probes the card before parsing options, and there
    # is no GPU in the sandbox. `serve` with no arguments prints its usage line and exits 2 before
    # it touches Python or the card (src/program/cli/serve.cpp), which proves the binary runs;
    # library resolution goes through the loader trace.
    installCheckPhase = ''
      runHook preInstallCheck
      if [ "$(head -c 4 "$out/bin/basalt" | od -An -tx1 | tr -d ' \n')" != "7f454c46" ]; then
        echo "basalt: not an ELF binary" >&2
        exit 1
      fi
      trace="$(LD_TRACE_LOADED_OBJECTS=1 "$out/bin/basalt" 2>&1)" || true
      if echo "$trace" | grep -q "not found"; then
        echo "basalt: unresolved libraries:" >&2
        echo "$trace" | grep "not found" >&2
        exit 1
      fi
      usage=$("$out/bin/caldera-serve" 2>&1) && usage="" || true
      case "$usage" in
        *"usage: basalt serve"*) ;;
        *) echo "caldera-serve: no usage line (binary broken?)" >&2; echo "$usage" >&2; exit 1 ;;
      esac
      [ -e "$out/serve/server.py" ] || { echo "serve/server.py missing from the output" >&2; exit 1; }
      # The server's model checks import these at run time; prove the tools/ lookups resolve from
      # the shipped layout (they crashed on a live host when tools/ was not shipped).
      "${python}/bin/python3" -c "import sys; sys.path.insert(0, '$out'); from serve.engine import modelfile; import tokenizer" \
        || { echo "serve runtime imports failed (tools/model_file.py or tools/tokenizer.py misplaced?)" >&2; exit 1; }
      runHook postInstallCheck
    '';

    meta = {
      description = "Caldera inference engine for AMD RDNA (Qwen4-35B-A3B, .basalt packs)";
      homepage = "https://github.com/yassinsolim/caldera";
      mainProgram = "caldera-serve";
      license = lib.licenses.mit;
      sourceProvenance = [lib.sourceTypes.fromSource];
      platforms = lib.platforms.linux;
    };
  });
in
  if gpuTargets == []
  then throw "hm-caldera: gpuTargets must name at least one gfx architecture (HIP is the only backend)"
  else engine
