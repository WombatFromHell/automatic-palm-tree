# Build-tier contract tests for the shared inference router. Two seams, both through the code a
# caller actually runs: the parser CLI (lib/inference-router.py) is invoked with literal YAML/JSON
# documents and its normalized invocation inspected, and the two fragment writers are built and run
# over stub config dirs. The writer seam is what proves .yaml is first-class and .json a backup, that
# a stem present as both is rejected instead of guessed, that an invalid document is skipped while the
# rest still route, and that the rendered fragment is still JSON text (which llama-swap reads).
{ ... }: let
  s = import ./support.nix;
  inherit (s) lib pkgs;
  python = pkgs.python3.withPackages (ps: [ps.pyyaml]);

  # The writers are read straight off the feature options (mkRouterConfig exports them), so this
  # never forces home.packages -- and with it the engine package -- into the build.
  valinorCfg = s.hmCfg (s.fixtureHost false ["hm-valinor" "hm-llamaswap"] {
    valinor.router.enable = true;
  });
  pyroclastCfg = s.hmCfg (s.fixtureHost false ["hm-pyroclast" "hm-llamaswap"] {
    pyroclast.router.enable = true;
    pyroclast.extraServeArgs = [ "--ctx" "32768" ];
  });
  # Both features contribute to the same hm-llamaswap router, so both fragments land in one dir.
  llamaswapDir = valinorCfg.features.llamaswap.fragmentDir;
in
  pkgs.runCommand "inference-router-contract" {
    nativeBuildInputs = [
      valinorCfg.features.valinor.fragmentWriter
      pyroclastCfg.features.pyroclast.fragmentWriter
      pkgs.jq
    ];
  } ''
    set -e

    # Parser contract: the CLI normalizes literal YAML/JSON documents into one invocation.
    ${python}/bin/python3 ${../tests/inference-router-test.py} ${../lib/inference-router.py}

    # hm-valinor writer. .yaml and .json both route; a document with no port takes the default;
    # a document with no usable model is logged and skipped, never fatal.
    export XDG_CONFIG_HOME="$out/home"
    mkdir -p "$XDG_CONFIG_HOME/valinor"
    printf 'model: yaml-model\nport: 9101\nserveArgs:\n  - --ctx-size\n  - "4096"\n  - --ctx-size\n  - "8192"\n' >"$XDG_CONFIG_HOME/valinor/yamlonly.yaml"
    printf '{"model": "json-model", "port": 9102, "serveArgs": ["--ctx-size=4096"]}\n' >"$XDG_CONFIG_HOME/valinor/jsononly.json"
    printf 'model: noport-model\nserveArgs: ["--ctx-size", "4096", "--ctx-size", "bad"]\n' >"$XDG_CONFIG_HOME/valinor/noport.yaml"
    printf 'port: 9103\n' >"$XDG_CONFIG_HOME/valinor/bad.yaml"
    valinor-router-config 2>"$out/valinor.err"
    jq -e '
      (.models | keys) == ["jsononly", "noport", "yamlonly"]
      and .models.yamlonly.proxy == "http://127.0.0.1:9101"
      and .models.jsononly.proxy == "http://127.0.0.1:9102"
      and .models.noport.proxy == "http://127.0.0.1:9938"
      and .models.yamlonly.capabilities.context == 8192
      and (.models.jsononly | has("capabilities") | not)
      and (.models.noport | has("capabilities") | not)
      and (.models | has("bad") | not)
      and (.models.yamlonly.cmd | contains("valinor-router-keep"))
      and (.models.yamlonly.cmdStop | contains("stop valinor-server@yamlonly.service"))
    ' "$out/home/${llamaswapDir}/valinor.yaml" >/dev/null
    grep -q "non-empty" "$out/valinor.err"

    # A stem present as both .yaml and .json is rejected, and the rejection writes nothing: the
    # fragment on disk keeps the models that did route.
    printf 'model: dup-yaml\n' >"$XDG_CONFIG_HOME/valinor/dup.yaml"
    printf '{"model": "dup-json"}\n' >"$XDG_CONFIG_HOME/valinor/dup.json"
    if valinor-router-config 2>"$out/valinor-dup.err"; then
      echo "valinor: a duplicate stem must be rejected" >&2
      exit 1
    fi
    grep -q "duplicate instance stem" "$out/valinor-dup.err"
    jq -e '(.models | keys) == ["jsononly", "noport", "yamlonly"]' \
      "$out/home/${llamaswapDir}/valinor.yaml" >/dev/null

    # hm-pyroclast writer: the same contract over its own dir, fragment and default port.
    mkdir -p "$XDG_CONFIG_HOME/pyroclast"
    printf 'model: yaml-model\nport: 9201\nserveArgs: "--ctx 4096 --ctx 8192"\n' >"$XDG_CONFIG_HOME/pyroclast/yamlonly.yaml"
    printf '{"model": "json-model", "port": 9202}\n' >"$XDG_CONFIG_HOME/pyroclast/jsononly.json"
    printf 'model: noport-model\n' >"$XDG_CONFIG_HOME/pyroclast/noport.yaml"
    pyroclast-router-config
    jq -e '
      (.models | keys) == ["jsononly", "noport", "yamlonly"]
      and .models.yamlonly.proxy == "http://127.0.0.1:9201"
      and .models.jsononly.proxy == "http://127.0.0.1:9202"
      and .models.noport.proxy == "http://127.0.0.1:9934"
      and .models.yamlonly.capabilities.context == 32768
      and .models.noport.capabilities.context == 32768
      and (.models.yamlonly.cmdStop | contains("stop pyroclast-server@yamlonly.service"))
    ' "$out/home/${llamaswapDir}/pyroclast.yaml" >/dev/null

    mkdir -p "$out"
  ''