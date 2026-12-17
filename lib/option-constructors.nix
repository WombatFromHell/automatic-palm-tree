# Denix-style option constructors, in this repo's shape.
#
# Denix's `strOption "foo"` fixes the type by the constructor's name; the description is a separate
# combinator, `description <option> <text>`. That argument order is wrong here: every option in
# this repo carries a description, so the port inverts it -- description first, type fixed by name:
#
#     strOpt = description: default: lib.mkOption { type = lib.types.str; ... };
#
# Only types with one obvious nixpkgs type live here. submodule, package, enum, oneOf and ints
# between a lo/hi keep `lib.mkOption`: their `type =` line is already one line, and a constructor
# adds a layer.
# Four things a positional `description: default` call cannot express, so the site stays mkOption:
# no default (the option is required), `internal = true`, a lo/hi int type, and `example` -- the
# last is why only nixos-swap's tmpfiles.d sysfs map stays hand-written.
#
# Reached the way fsLib and inferenceRouter are: lib/default.nix imports it once and hands it to
# lib/builders.nix, which puts it in specialArgs, so a module destructures `optLib` directly. The
# host schema takes it as a plain argument, since it is a function call rather than a module.
# Those specialArgs reach options nested inside a `types.submodule` as well, not just the top level
# (proved by tests/suite.nix), so a submodule's own options may use these too.
{ lib }:
let
  mk = type: description: default: lib.mkOption {inherit type description default;};
in {
  strOpt = mk lib.types.str;
  boolOpt = mk lib.types.bool;
  portOpt = mk lib.types.port;
  intOpt = mk lib.types.int;
  listOpt = mk (lib.types.listOf lib.types.str);
  attrStrOpt = mk (lib.types.attrsOf lib.types.str);
  nullStrOpt = mk (lib.types.nullOr lib.types.str);
}