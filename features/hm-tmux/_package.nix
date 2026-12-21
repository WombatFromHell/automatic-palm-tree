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
  zlib,
  systemdLibs,
  libutempter,
}: let
  # A source fetch frozen to a commit tmux never tagged, so the lock carries a rev and no version.
  # fetch_mode = "build" keeps the download at build time, so evaluating a config never fetches.
  pin = tackPins._meta.tmux;
  src = tackPins.tmux;
in
  stdenv.mkDerivation {
    pname = "tmux";
    version = pin.version or pin.rev;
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
        zlib # --enable-sixel turns on image support, which links it
      ]
      ++ lib.optionals stdenv.hostPlatform.isLinux [
        systemdLibs
        libutempter
      ];

    configureFlags =
      [
        # No --sysconfdir: tmux's configure normalises it to /etc itself (configure.ac:56).
        # No --localstatedir: nothing in the tree reads it.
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
