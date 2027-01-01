# Build-tier contract tests for the shared inference router. Two seams, both through the code a
# caller actually runs: the parser CLI (lib/inference-router.py) is invoked with literal YAML/JSON
# documents and its normalized invocation inspected, and the three fragment writers are built and run
# over stub config dirs. The writer seam is what proves .yaml is first-class and .json a backup, that
# a stem present as both is rejected instead of guessed, that an invalid document is skipped while the
# rest still route, and that the rendered fragment is idiomatic YAML whose commands are names, not
# baked store paths.
let
  s = import ./support.nix;
  inherit (s) pkgs;
  python = pkgs.python3.withPackages (ps: [ps.pyyaml]);

  # The writers are read straight off the feature options (mkRouterConfig exports them), so this
  # never forces home.packages -- and with it the engine package -- into the build.
  valinorCfg = s.hmCfg (s.fixtureHost false ["hm-valinor" "hm-llamaswap"] {
    valinor.router.enable = true;
  });
  pyroclastCfg = s.hmCfg (s.fixtureHost false ["hm-pyroclast" "hm-llamaswap"] {
    pyroclast = {
      router.enable = true;
      extraServeArgs = ["--ctx" "32768"];
      maxTokens = 16384;
    };
  });
  # All three features contribute to the same hm-llamaswap router, so their fragments land in one dir.
  radianceCfg = s.hmCfg (s.fixtureHost false ["hm-radiance" "hm-llamaswap"] {
    radiance = {
      router.enable = true;
      runConfigs.shipped = ''
        server:
          host: 127.0.0.1
          port: 9935
        models:
          shipped:
            max-model-len: 32768
      '';
    };
  });

  llamaswapDir = valinorCfg.features.llamaswap.fragmentDir;
in
  pkgs.runCommand "inference-router-contract" {
    nativeBuildInputs = [
      valinorCfg.features.valinor.fragmentWriter
      pyroclastCfg.features.pyroclast.fragmentWriter
      radianceCfg.features.radiance.fragmentWriter
      pkgs.jq
    ];
  } ''
    set -e

    yaml_json() {
      ${python}/bin/python3 -c 'import json, sys, yaml; json.dump(yaml.safe_load(open(sys.argv[1])), sys.stdout)' "$1"
    }

    # Parser contract: the CLI normalizes literal YAML/JSON documents into one invocation.
    ${python}/bin/python3 ${../tests/inference-router-test.py} ${../lib/inference-router.py}

    # hm-valinor writer. .yaml and .json both route; a document with no port takes the default;
    # a document with no usable model is logged and skipped, never fatal.
    export XDG_CONFIG_HOME="$out/home"
    mkdir -p "$XDG_CONFIG_HOME/valinor"
    printf 'model: yaml-model\nport: 9101\nserveArgs:\n  - --ctx-size\n  - "4096"\n  - --ctx-size\n  - "8192"\n' >"$XDG_CONFIG_HOME/valinor/yamlonly.yaml"
    printf '{"model": "json-model", "port": 9102, "serveArgs": ["--ctx-size=4096"]}\n' >"$XDG_CONFIG_HOME/valinor/jsononly.json"
    printf 'model: noport-model\nserveArgs: ["--ctx-size", "4096", "--ctx-size", "bad"]\n' >"$XDG_CONFIG_HOME/valinor/noport.yaml"
    printf 'model: limit-model\ncontextWindow: 131072\nmaxTokens: 32768\n' >"$XDG_CONFIG_HOME/valinor/limits.yaml"
    printf 'port: 9103\n' >"$XDG_CONFIG_HOME/valinor/bad.yaml"
    valinor-router-config 2>"$out/valinor.err"
    grep -q '^models:$' "$out/home/${llamaswapDir}/valinor.yaml"
    if grep -q '/nix/store/' "$out/home/${llamaswapDir}/valinor.yaml"; then
      echo "valinor: fragment must not bake store paths" >&2
      exit 1
    fi
    yaml_json "$out/home/${llamaswapDir}/valinor.yaml" | jq -e '
      (.models | keys) == ["jsononly", "limits", "noport", "yamlonly"]
      and .models.yamlonly.proxy == "http://127.0.0.1:9101"
      and .models.jsononly.proxy == "http://127.0.0.1:9102"
      and .models.noport.proxy == "http://127.0.0.1:9938"
      and .models.yamlonly.capabilities.context == 8192
      and .models.yamlonly.metadata.context_window == 8192
      and .models.yamlonly.metadata.max_tokens == 2048
      and .models.yamlonly.filters.setParams.max_tokens == 2048
      and .models.limits.capabilities.context == 131072
      and .models.limits.metadata.context_window == 131072
      and .models.limits.metadata.max_tokens == 32768
      and .models.limits.filters.setParams.max_tokens == 32768
      and (.models.jsononly | has("capabilities") | not)
      and (.models.jsononly | has("metadata") | not)
      and (.models.jsononly | has("filters") | not)
      and (.models.noport | has("capabilities") | not)
      and (.models.noport | has("metadata") | not)
      and (.models.noport | has("filters") | not)
      and (.models | has("bad") | not)
      and .models.yamlonly.cmd == "valinor-router-keep yamlonly"
      and .models.yamlonly.cmdStop == "systemctl --user stop valinor-server@yamlonly.service"
    ' >/dev/null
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
    yaml_json "$out/home/${llamaswapDir}/valinor.yaml" |
      jq -e '(.models | keys) == ["jsononly", "limits", "noport", "yamlonly"]' >/dev/null

    # hm-pyroclast writer: the same contract over its own dir, fragment and default port.
    mkdir -p "$XDG_CONFIG_HOME/pyroclast"
    printf 'model: yaml-model\nport: 9201\nserveArgs: "--ctx 4096 --ctx 8192"\nmaxTokens: 4096\n' >"$XDG_CONFIG_HOME/pyroclast/yamlonly.yaml"
    printf '{"model": "json-model", "port": 9202}\n' >"$XDG_CONFIG_HOME/pyroclast/jsononly.json"
    printf 'model: noport-model\n' >"$XDG_CONFIG_HOME/pyroclast/noport.yaml"
    pyroclast-router-config
    grep -q '^models:$' "$out/home/${llamaswapDir}/pyroclast.yaml"
    if grep -q '/nix/store/' "$out/home/${llamaswapDir}/pyroclast.yaml"; then
      echo "pyroclast: fragment must not bake store paths" >&2
      exit 1
    fi
    yaml_json "$out/home/${llamaswapDir}/pyroclast.yaml" | jq -e '
      (.models | keys) == ["jsononly", "noport", "yamlonly"]
      and .models.yamlonly.proxy == "http://127.0.0.1:9201"
      and .models.jsononly.proxy == "http://127.0.0.1:9202"
      and .models.noport.proxy == "http://127.0.0.1:9934"
      and .models.yamlonly.capabilities.context == 32768
      and .models.yamlonly.metadata.context_window == 32768
      and .models.yamlonly.metadata.max_tokens == 4096
      and .models.yamlonly.filters.setParams.max_tokens == 4096
      and .models.noport.capabilities.context == 32768
      and .models.noport.metadata.context_window == 32768
      and .models.noport.metadata.max_tokens == 16384
      and .models.noport.filters.setParams.max_tokens == 16384
      and .models.jsononly.metadata.context_window == 32768
      and .models.jsononly.metadata.max_tokens == 16384
      and .models.jsononly.filters.setParams.max_tokens == 16384
      and .models.yamlonly.cmd == "pyroclast-router-keep yamlonly"
      and .models.yamlonly.cmdStop == "systemctl --user stop pyroclast-server@yamlonly.service"
    ' >/dev/null

    # hm-radiance writer: preserve native YAML discovery, served-name IDs, stem units,
    # runConfigs fallback, invalid-document entries, absolute commands, and capabilities-only
    # rewrite suppression through the actual generated program.
    mkdir -p "$XDG_CONFIG_HOME/radiance"
    printf 'server:\n  host: 127.0.0.1\n  port: 9935\nmodels:\n  demo:\n    max-model-len: 32768\n' >"$XDG_CONFIG_HOME/radiance/demo.yml"
    printf 'server:\n  port: 9940\nmodels:\n  served:\n    max-model-len: 65536\n' >"$XDG_CONFIG_HOME/radiance/multi.yaml"
    printf 'not: [valid\n' >"$XDG_CONFIG_HOME/radiance/broken.yml"
    radiance-router-config 2>"$out/radiance.err"
    yaml_json "$out/home/${llamaswapDir}/radiance.yaml" | jq -e '
      (.models | keys) == ["broken", "demo", "served", "shipped"]
      and .models.demo.proxy == "http://127.0.0.1:9935"
      and .models.demo.capabilities.context == 32768
      and (.models.demo.cmd | startswith("/nix/store/"))
      and (.models.demo.cmdStop | endswith("radiance-server@demo.service"))
      and .models.served.proxy == "http://127.0.0.1:9940"
      and .models.served.capabilities.context == 65536
      and .models.broken.proxy == "http://127.0.0.1:8000"
      and .models.shipped.capabilities.context == 32768
    ' >/dev/null
    grep -q 'broken.yml' "$out/radiance.err"
    grep -q '^{"models":' "$out/home/${llamaswapDir}/radiance.yaml"
    cp "$out/home/${llamaswapDir}/radiance.yaml" "$out/radiance.before"
    printf 'server:\n  host: 127.0.0.1\n  port: 9935\nmodels:\n  demo:\n    max-model-len: 65536\n' >"$XDG_CONFIG_HOME/radiance/demo.yml"
    radiance-router-config 2>"$out/radiance-capabilities.err"
    cmp "$out/radiance.before" "$out/home/${llamaswapDir}/radiance.yaml"

    mkdir -p "$out"
  ''
