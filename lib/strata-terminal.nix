# The Strata Terminal server's Python environment, in one definition: hm-strata (pinned tree) and
# hm-polystrata (release tag) ship the same Terminal code, so the import list is one fact, not two
# that can drift apart. hm-caldera's basalt server is a different tree and keeps its own list.
#
# What terminal/strata.py's preflight names (SERVER_PACKAGES): everything `serve` imports.
pkgs:
pkgs.python3.withPackages (ps: [
  ps.jinja2
  ps.pyyaml
  ps.regex
  ps.psutil
  ps.requests
  ps.numpy
  ps.pillow
])
