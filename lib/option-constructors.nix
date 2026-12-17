# Denix-style option constructors, in this repo's shape.
#
# Denix's `strOption "foo"` fixes the type by the constructor's name; the description is a separate
# combinator, `description <option> <text>`. That argument order is wrong here: every option in
# this repo carries a description, so the port inverts it -- description first, type fixed by name:
#
#     strOpt = description: default: lib.mkOption { type = lib.types.str; ... };
#
# Only types with one obvious nixpkgs type live here. attrsOf, submodule, package, enum and oneOf
# keep `lib.mkOption`: their `type =` line is already one line, and a constructor adds a layer.
# Options with no default are required, and a constructor that takes `default` cannot say so;
# `internal = true` has nowhere to go in a positional call either. Both stay `lib.mkOption`.
#
# Reached the way fsLib and inferenceRouter are: lib/builders.nix puts it in specialArgs, so a
# module destructures `optLib` instead of importing anything.
{ lib }:
let
  mk = type: description: default: lib.mkOption {inherit type description default;};
in {
  strOpt = mk lib.types.str;
  boolOpt = mk lib.types.bool;
  portOpt = mk lib.types.port;
  intOpt = mk lib.types.int;
  listOpt = mk (lib.types.listOf lib.types.str);
}