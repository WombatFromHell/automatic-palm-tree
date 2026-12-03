# 'pi-web': the Web UI for Pi sessions, built from the commit .tack pins (see
# ./_package.nix).
#
# Opt-in through the host feature list (hosts/<host>/default.nix or a profile → "hm-piweb"), like
# every other feature — the feature list is the gate, no extra enable flag.
#
# The three binaries go on PATH through home.packages: pi-web (TUI), pi-web-server (the web server)
# and pi-web-sessiond (the session supervisor), and the two systemd units are declared here, so
# `pi-web install` is never needed: that writes units into ~/.config/systemd from a launcher outside
# the store, and `pi-web update` runs `npm install -g`. The store tree is the installation and
# `tack update piweb` moves it -- Nix rewrites these units on every switch, so they never point at a
# deleted store path.
{pkgs, ...}: let
  # Bound, not written inside the list literal: `[f x {}]` is a three-element list in Nix.
  pi-web = pkgs.callPackage ./_package.nix {};
in {
  home.packages = [pi-web];
  # Upstream's two units as Nix declares them (src/nativeServices/serviceRendering.ts:19-28,
  # servicePlan.ts:489-504): Type=simple, Restart=on-failure + RestartSec=2, WantedBy=default.target.
  # ExecStart names the store launcher directly -- _package.nix:65 pins an absolute node shebang, so
  # upstream's `/usr/bin/env -lc` login-shell wrapper is not needed. sessiond owns the Pi sessions,
  # PTY terminals, projects and server plugins (it listens on <dataDir>/sessiond.sock), so the
  # gateway starts after it and pulls it up (servicePlan.ts:503-504).
  systemd.user.services = {
    pi-web-sessiond = {
      Unit.Description = "PI WEB session daemon";
      Service = {
        Type = "simple";
        ExecStart = "${pi-web}/bin/pi-web-sessiond";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = ["default.target"];
    };
    pi-web = {
      Unit = {
        Description = "PI WEB server";
        # The weak dependency that pulls the daemon up first (servicePlan.ts:503-504).
        After = ["pi-web-sessiond.service"];
        Wants = ["pi-web-sessiond.service"];
      };
      Service = {
        Type = "simple";
        ExecStart = "${pi-web}/bin/pi-web-server";
        Restart = "on-failure";
        RestartSec = 2;
      };
      Install.WantedBy = ["default.target"];
    };
  };
}
