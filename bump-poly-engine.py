#!/usr/bin/env python3
"""Point the polystrata-engine pin at the newest final release's RDNA4 asset.

tack cannot discover this asset itself: the filename carries an engine
source-tree hash that no git metadata derives, so the url is a hand act.
This script does the hand act: GitHub API -> newest vN.N.N-poly.N release
(same shape the polystrata-terminal tag template matches, so both pins land
on the same release) -> strata-poly-linux-x64-hip-rdna4-*.tar.gz -> rewrite
the url line. It deliberately does not run tack; relock separately with:

    tack update polystrata-engine

and check `git diff` afterwards (tack 2.0.0's external-edit reconcile has
been seen mangling unrelated pins' urls).
"""
import json
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path

API = "https://api.github.com/repos/simplexai-labs/PolyStrata/releases?per_page=30"
FINAL = re.compile(r"^v\d+\.\d+\.\d+-poly\.\d+$")
ASSET = re.compile(r"^strata-poly-linux-x64-hip-rdna4-.*\.tar\.gz$")
PINS = Path(__file__).resolve().parent / ".tack" / "pins.toml"
URL_RE = re.compile(r'(\[inputs\.polystrata-engine\][^\[]*?url = )"([^"]+)"', re.S)


def main() -> None:
    try:
        with urllib.request.urlopen(API, timeout=30) as resp:
            releases = json.load(resp)
    except urllib.error.HTTPError as err:
        sys.exit(f"GitHub API {err.code}: {err.reason}")
    rel = next((r for r in releases if not r["draft"] and FINAL.match(r["tag_name"])), None)
    if rel is None:
        sys.exit("no final (non-rc/hotfix) release found")
    asset = next((a for a in rel["assets"] if ASSET.match(a["name"])), None)
    if asset is None:
        sys.exit(f"{rel['tag_name']} has no linux rdna4 asset")
    url = asset["browser_download_url"]

    text = PINS.read_text()
    match = URL_RE.search(text)
    if match is None:
        sys.exit("[inputs.polystrata-engine] url line not found")
    if match.group(2) == url:
        print(f"already at {rel['tag_name']}")
        return
    PINS.write_text(text[: match.start(2)] + url + text[match.end(2) :])
    print(f"{rel['tag_name']}: {asset['name']}")
    print(f"sha256 {asset['digest'].split(':', 1)[1]}")
    print("next: tack update polystrata-engine")


main()