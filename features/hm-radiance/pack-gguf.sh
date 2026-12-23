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

src=${1:?usage: pack-gguf MODEL.gguf [OUT.rad] [extra rad-convert arguments]}
[ -f "$src" ] || {
  echo "pack-gguf: no such file: $src" >&2
  exit 1
}
shift
# An argument starting with a dash is rad-convert's, so the output path is optional with no
# separator: "pack-gguf foo.gguf" and "pack-gguf foo.gguf out.rad --debug-graph" both mean what
# they read as.
out=""
if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then
  out=$1
  shift
fi
out=${out:-${src%.gguf}.rad}
mkdir -p "$(dirname "$out")"
out=$(realpath "$out")

# The skeleton is a sparse file the size of the model (27 GiB apparent for a 30B) and rad-convert
# writes beside it, so scratch goes where the model lives, never a tmpfs, and always goes away.
work=$(mktemp -d "$(dirname "$out")/.$(basename "${out%.rad}").pack.XXXXXX")
trap 'rm -rf "$work"' EXIT

echo "pack-gguf: skeleton"
skeleton.py "$src" "$work/skel" --src-path "$src"

export RADIANCE_HOME=@plugin@:@radiance@
args=(skel --recipe skel/recipe.txt --sources "$work/sources.jsonl" "$@")
cd "$work"

echo "pack-gguf: plan"
rad-convert "${args[@]}" --plan-only -o /dev/null

echo "pack-gguf: convert"
rad-convert "${args[@]}" -o "$out"
echo "pack-gguf: $out ($(du -h "$out" | cut -f1))"