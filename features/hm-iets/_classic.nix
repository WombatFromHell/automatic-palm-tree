# The PATH entry that makes `nix` mean iets without removing the real Nix.
#
# iets dispatches on argv[0]: the classic names are the same binary under different names, so a
# symlink farm pointing `nix`, `nix-build`, `nix-shell` and `nix-instantiate` at it is what upstream
# itself installs. Everything else in the real Nix's bin/ keeps its own target.
#
# The fall-through is the part a farm cannot skip. For a command iets does not implement (`divergences.md`
# lists nix develop, nix eval, nix profile, nix store, nix flake show, nix flake update,
# nix flake cleanup), iets execs the real nix, and finds it by reading `share/iets/real-nix-bin`
# beside the bin/ directory the entry was invoked from, walking symlink hops until it reaches a real
# one. NixOS's system path and Home Manager's generation are symlink farms over ours, so the marker
# travels one hop with them and the fallback resolves on both modes. Without it the fallback finds
# whatever `nix-store` sits beside, which in this farm is iets itself.
{
  lib,
  pkgs,
  nix,
  iets,
}: let
  # The names iets answers itself, in its own dispatch order. `nix-store` is deliberately not one
  # of them: it is how iets locates the real nix when there is no marker, so shadowing it would
  # send the fallback back into iets.
  shadowed = ["nix" "nix-build" "nix-shell" "nix-instantiate"];
  # Space-separated for the shell loop: a list cannot be interpolated into a string.
  shadowedCmd = lib.concatStringsSep " " shadowed;
in
  pkgs.runCommand "iets-classic" {
    # Naming the entry, not the program: `nix` is what a user types, and this is the shim, not the
    # pinned evaluator. No version in the name -- the farm changes whenever the nix it mirrors does.
    meta = {
      description = "PATH shim answering the classic nix commands with iets, falling through to the real Nix";
      homepage = "https://github.com/numtide/iets";
      license = lib.licenses.lgpl21Plus;
      platforms = iets.meta.platforms;
    };
    passthru = {
      inherit shadowed;
    };
  } ''
    mkdir -p "$out/bin" "$out/share/iets"

    # Every real tool first, so the farm is a superset: nothing is dropped, only redirected.
    # basename, not a bash parameter expansion: a `$` before `{}` inside a Nix string interpolates.
    for f in ${nix}/bin/*; do ln -s "$f" "$out/bin/$(basename "$f")"; done

    # The marker is plain text, trimmed by iets on read; a comment would become part of the path.
    echo "${nix}/bin" > "$out/share/iets/real-nix-bin"

    # Then the four names iets dispatches on overwrite the copies above, so -f is required.
    for name in ${shadowedCmd}; do ln -sf "${iets}/bin/iets" "$out/bin/$name"; done
  ''
