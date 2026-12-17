# Build-tier smoke for hm-polystrata's router fragment writer. The eval suites read its text, and
# text cannot see a jq syntax error inside the quoted program: one shipped (a stray paren around
# the ctx def), every refresh died at compile with exit 3, and no polystrata.yaml ever landed --
# while every substring assertion still passed. So this builds the shipped writer, runs it over
# stub run configs, and checks the fragment it writes: one model per config file, a config that
# does not parse keeps its name without capabilities instead of killing the fragment, and
# --max-context reaches capabilities.context. The fragment is JSON text in a .yaml file (YAML is
# a superset of JSON, which is what llama-swap's parser reads), so jq asserts it.
let
  s = import ./support.nix;
  inherit (s) lib pkgs;

  cfg = s.hmCfg (s.fixtureHost false ["hm-polystrata" "hm-llamaswap"] {
    polystrata.router.enable = true;
  });

  writer =
    lib.findFirst (p: s.pkgName p == "polystrata-router-config")
    (throw "no polystrata-router-config program")
    cfg.home.packages;
in
  pkgs.runCommand "polystrata-router-fragment-check" {nativeBuildInputs = [writer pkgs.jq];} ''
    export XDG_CONFIG_HOME="$out/home"
    export POLYSTRATA_CONFIG_DIR="$PWD/configs"
    mkdir -p configs
    printf '%s' '{"args":["--max-context","131072"]}' >configs/m1.json
    printf '%s' 'not json {' >configs/broken.json
    polystrata-router-config || exit 1
    # jq is the last command, so its verdict is the build's. contains() over test(): no regex escaping.
    jq -e '
      (.models | keys) == ["broken", "m1"]
      and .models.m1.capabilities.context == 131072
      and (.models.broken | has("capabilities") | not)
      and (.models.m1.cmd | contains("polystrata-router-keep"))
      and (.models.m1.cmdStop | contains("stop polystrata-server@m1.service"))
    ' "$out/home/${cfg.features.llamaswap.fragmentDir}/polystrata.yaml" >/dev/null
  ''
