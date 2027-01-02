{
  lazygit,
  tackPins,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json: a source fetch frozen to the
  # diffColors commit (2a736d5), not a release, so the lock carries a rev and no version.
  # fetch_mode = "build" keeps the download at build time, so evaluating a config never
  # fetches; tackPins.lazygit is the unpacked tree (the resolver's nested `source` path).
  pin = tackPins._meta.lazygit;
  version = pin.version or pin.rev;
in
  # nixpkgs' lazygit is a buildGoModule with vendorHash = null and the main package at the
  # root, so only the source, the version stamped into the binary and the changelog move
  # with the pin; the build itself is nixpkgs'. The caller's package set supplies `lazygit`
  # (unstable in ./home.nix, the stable set in tests/pins.nix, which forces only `version`).
  lazygit.overrideAttrs (_old: {
    inherit version;
    src = tackPins.lazygit;
    # overrideAttrs inherits the old ldflags, which already carry the nixpkgs version.
    ldflags = [
      "-X main.version=${version}"
      "-X main.buildSource=nix"
    ];
    meta.changelog = "https://github.com/jesseduffield/lazygit/commit/${version}";
  })
