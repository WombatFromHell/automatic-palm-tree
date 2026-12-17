# Denix-style option constructors, in this repo's shape.
#
# Denix's `strOption "foo"` fixes the type by the constructor's name; the description is a separate
# combinator, `description <option> <text>`. That argument order is wrong here: every option in
# this repo carries a description, so the port inverts it -- description first, type fixed by name:
#
#     strOpt = description: default: lib.mkOption { type = lib.types.str; ... };
#
# shortcut: positional args cannot catch a description/default swap between same-typed values
# (`strOpt "8080" "Port"` sets description "8080" and default "Port", and still evaluates);
# move to a record argument if one ever ships.
# Only types with one obvious nixpkgs type live here, and a constructor's name states that type
# (`strListOpt` is a list of str, not a list). Everything else keeps `lib.mkOption`, whose
# `type =` line is already one line: submodule, package, enum, oneOf, int bounds and subtypes
# (`ints.between`, `ints.positive`, `nullOr int`), and the non-string list and attr types
# (`listOf unspecified`, `attrsOf anything`).
# Four things a positional `description: default` call cannot express, so the site stays mkOption:
# no default (the option is required), `internal = true`, a lo/hi int type, and `example` -- the
# last is why only nixos-swap's tmpfiles.d sysfs map stays hand-written.
#
# Reached the way fsLib and inferenceRouter are: lib/default.nix imports it once and hands it to
# lib/builders.nix, which puts it in specialArgs, so a module destructures `optLib` directly. The
# host schema takes it as a plain argument, since it is a function call rather than a module.
# Those specialArgs reach options nested inside a `types.submodule` as well, not just the top level
# (proved by hm-strata's and hm-polystrata's nested run-config options, whose suites pass), so a
# submodule's own options may use these too.
{ lib }:
let
  mk = type: description: default: lib.mkOption {inherit type description default;};
in {
  strOpt = mk lib.types.str;
  boolOpt = mk lib.types.bool;
  portOpt = mk lib.types.port;
  intOpt = mk lib.types.int;
  strListOpt = mk (lib.types.listOf lib.types.str);
  attrStrOpt = mk (lib.types.attrsOf lib.types.str);
  nullStrOpt = mk (lib.types.nullOr lib.types.str);
}