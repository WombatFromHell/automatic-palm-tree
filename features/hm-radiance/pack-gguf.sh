#!/usr/bin/env bash
# Pack a GGUF into a .rad container radiance can serve. Two steps, because that is what packing
# is: skeleton.py writes the stub checkpoint and the recipe rad-convert reads, rad-convert reads
# the GGUF and writes the container. RADIANCE_HOME is not optional -- the arch plugin in it is
# what decides every declare, so a stale build packs a model the installed server cannot load.
#
#   pack-gguf MODEL.gguf [OUT.rad] [extra rad-convert arguments]
#
# The plan gate (--plan-only) runs first: it is what answers "is this GGUF supported", in about a
# second, before any bytes are written. Anything it refuses -- an unknown family, a weight type no
# kernel serves, a shape that does not divide -- is printed as rad-convert printed it.
set -eu

usage() {
  cat <<'EOF'
usage: pack-gguf MODEL.gguf [OUT.rad] [--ple-key FILE] [extra rad-convert arguments]

  --check PACK.rad run the empty-weight guard on a container already on disk and exit (no packing).
                   A weight copied out of the sparse donor's hole is all zeros; the server loads
                   such a pack and writes gibberish.
  --ple-key FILE   n-gram key projection as raw bf16, for when the GGUF's ple_key is quantised.
                   By default it is dequantised from the GGUF itself -- llama.cpp computes from
                   the same q6_K values -- so this is only for substituting your own.
  -h, --help       print this and exit.
EOF
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then usage; exit 0; fi

# Auditing an existing container needs neither the GGUF nor a skeleton, so it branches out here.
if [ "${1:-}" = "--check" ]; then
  shift
  pack=${1:?usage: pack-gguf --check PACK.rad}
  [ -f "$pack" ] || {
    echo "pack-gguf: no such pack: $pack" >&2
    exit 1
  }
  pack=$(realpath "$pack")
  list=$(mktemp)
  trap 'rm -f "$list"' EXIT
  rad-info -v "$pack" >"$list"
  check_pack.py "$list" "$pack"
fi

src=${1:?run 'pack-gguf --help' for usage}
[ -f "$src" ] || {
  echo "pack-gguf: no such file: $src" >&2
  exit 1
}
# Absolute before anything cds into $work: rad-convert/ggufimport reopen the GGUF by this path.
src=$(realpath "$src")
shift

# --ple-key belongs to skeleton.py, dashed args to rad-convert, and the first bare word is OUT.
ple_key=""
rest=()
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ple-key)   ple_key=${2:?"--ple-key needs a file"}; shift 2 ;;
    --ple-key=*) ple_key=${1#--ple-key=}; shift ;;
    -*)          rest+=("$1"); shift ;;
    *)           if [ -z "$out" ]; then out=$1; else rest+=("$1"); fi; shift ;;
  esac
done
out=${out:-${src%.gguf}.rad}
mkdir -p "$(dirname "$out")"
out=$(realpath "$out")

# The skeleton is a sparse file the size of the model (27 GiB apparent for a 30B) and rad-convert
# writes beside it, so scratch goes where the model lives, never a tmpfs, and always goes away.
work=$(mktemp -d "$(dirname "$out")/.$(basename "${out%.rad}").pack.XXXXXX")
trap 'rm -rf "$work"' EXIT

echo "pack-gguf: skeleton"
skel_args=("$src" "$work/skel" --src-path "$src")
[ -n "$ple_key" ] && skel_args+=(--ple-key "$ple_key")
set +e
skeleton.py "${skel_args[@]}" >"$work/skel.log" 2>&1
rc=$?
set -e
cat "$work/skel.log"
if [ $rc -ne 0 ] && [ -z "$ple_key" ] && grep -q ple_key "$work/skel.log"; then
  # The one refusal we can answer ourselves: dequantise the ple_key from the GGUF and retry.
  ple_key="$work/ple_key-bf16.bin"
  echo "pack-gguf: ple_key is quantised; dequantising it from the GGUF"
  ple_dequant.py "$src" "$ple_key"
  skeleton.py "${skel_args[@]}" --ple-key "$ple_key"
elif [ $rc -ne 0 ]; then
  exit $rc
fi

export RADIANCE_HOME=@plugin@:@radiance@
args=(skel --recipe skel/recipe.txt --sources "$work/sources.jsonl" "${rest[@]}")
cd "$work"

echo "pack-gguf: plan"
rad-convert "${args[@]}" --plan-only -o /dev/null

echo "pack-gguf: convert"
rad-convert "${args[@]}" -o "$out"
echo "pack-gguf: $out ($(du -h "$out" | cut -f1))"