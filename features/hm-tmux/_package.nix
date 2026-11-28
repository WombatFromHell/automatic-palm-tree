{
  lib,
  stdenv,
  tackPins,
  autoreconfHook,
  bison,
  pkg-config,
  libevent,
  ncurses,
  utf8proc,
  systemdLibs,
  libutempter,
}: let
  # The pin lives in .tack/pins.toml and .tack/pins.lock.json. tack reads the tag off the lock, so
  # the version here is the tag it resolved; fetch_mode = "build" keeps the download at build time,
  # exactly as fetchFromGitHub did, so evaluating a config never fetches.
  pin = tackPins._meta.tmux;
  src = tackPins.tmux;
in
  stdenv.mkDerivation {
    pname = "tmux";
    inherit (pin) version;
    inherit src;

    outputs = [
      "out"
      "man"
    ];

    nativeBuildInputs = [
      autoreconfHook
      bison
      pkg-config
    ];

    buildInputs =
      [
        libevent
        ncurses
        utf8proc
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [
        systemdLibs
        libutempter
      ];

    configureFlags =
      [
        "--sysconfdir=/etc"
        "--localstatedir=/var"
        "--enable-sixel"
        "--enable-utf8proc"
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [
        "--enable-systemd"
        "--enable-utempter"
      ];

    enableParallelBuilding = true;

    meta = {
      description = "Terminal multiplexer (git build)";
      homepage = "https://tmux.github.io/";
      license = lib.licenses.bsd3;
      platforms = lib.platforms.unix;
      mainProgram = "tmux";
    };
  }
