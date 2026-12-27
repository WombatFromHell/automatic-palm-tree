# Build-tier smoke for both shipped document-server wrappers. The eval suites inspect wrapper
# text; this runs the wrappers with stub engines and YAML documents to prove argv, environment,
# command prefixes, engine: expansion, and Valinor's pre-exec hook.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  valinorCfg = s.hmCfg (s.fixtureHost false ["hm-valinor" "hm-llamaswap"] {
    valinor = {
      router.enable = true;
      extraServeArgs = [ "--bind" "0.0.0.0" ];
    };
  });
  pyroclastCfg = s.hmCfg (s.fixtureHost false ["hm-pyroclast" "hm-llamaswap"] {
    pyroclast = {
      router.enable = true;
      extraServeArgs = [ "--bind" "0.0.0.0" ];
    };
  });
  pkgOf = name: cfg:
    lib.findFirst (p: s.pkgName p == name) (throw "no ${name} package") cfg.home.packages;
in
  pkgs.runCommand "inference-runtime-check" {
    nativeBuildInputs = [
      (pkgOf "valinor-server" valinorCfg)
      (pkgOf "pyroclast-server" pyroclastCfg)
      pkgs.diffutils
    ];
  } ''
    set -eu
    mkdir -p "$out" bin valinor-config pyroclast-config logs

    cat >bin/valinor-engine <<'EOF'
    #!/bin/sh
    printf '%s\n' "$@" >"$LOG_DIR/valinor.args"
    printf '%s\n' "$GGML_CUDA_MOE_ARENA_MB" >"$LOG_DIR/valinor.env"
    printf '%s\n' "$LD_LIBRARY_PATH" >"$LOG_DIR/valinor.ld"
    EOF
    cat >bin/pyroclast-engine <<'EOF'
    #!/bin/sh
    printf '%s\n' "$@" >"$LOG_DIR/pyroclast.args"
    printf '%s\n' "$PYROCLAST_TEST" >"$LOG_DIR/pyroclast.env"
    EOF
    chmod +x bin/valinor-engine bin/pyroclast-engine

    cat >valinor-config/m1.yaml <<'EOF'
    model: /models/valinor
    port: 10001
    serveArgs:
      - --ctx-size
      - "131072"
      - engine:draft/vocab.bin
    env:
      GGML_CUDA_MOE_ARENA_MB: 8192
    EOF
    cat >pyroclast-config/p1.yaml <<'EOF'
    model: /models/pyroclast
    serveArgs: |
      --ple 'engine:sidecar.json'
    env:
      PYROCLAST_TEST: yaml
    EOF

    export LOG_DIR="$PWD/logs"
    export VALINOR_BIN="$PWD/bin/valinor-engine"
    export VALINOR_RPATH=/runtime
    export VALINOR_CONFIG_DIR="$PWD/valinor-config"
    export PYROCLAST_BIN="$PWD/bin/pyroclast-engine"
    export PYROCLAST_HIP=/hip/libamdhip64.so
    export PYROCLAST_CONFIG_DIR="$PWD/pyroclast-config"

    valinor-server m1
    pyroclast-server p1

    cat >expected-valinor <<EOF
    --model
    /models/valinor
    --port
    10001
    --ctx-size
    131072
    $PWD/bin/draft/vocab.bin
    --bind
    0.0.0.0
    EOF
    cat >expected-pyroclast <<EOF
    serve
    --model
    /models/pyroclast
    --port
    9934
    --ple
    $PWD/bin/sidecar.json
    --bind
    0.0.0.0
    EOF
    diff -u expected-valinor logs/valinor.args
    diff -u expected-pyroclast logs/pyroclast.args
    grep -Fx 8192 logs/valinor.env
    grep -Fx yaml logs/pyroclast.env
    grep -F /runtime: logs/valinor.ld

    if env -u PYROCLAST_HIP pyroclast-server p1 >logs/missing-hip.log 2>&1; then
      echo "pyroclast-server accepted a missing PYROCLAST_HIP" >&2
      exit 1
    fi
    grep -F PYROCLAST_HIP logs/missing-hip.log
  ''
