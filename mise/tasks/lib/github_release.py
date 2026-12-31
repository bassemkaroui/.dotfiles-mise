"""Pick a release asset out of a GitHub `releases` API response.

    github_release.py REGEX < releases.json

Prints "tag<TAB>url<TAB>sha256" (sha256 may be empty) for the first stable
release with an asset whose whole name matches REGEX. The newest release does not
always have one: Obsidian ships some without an AppImage.

Exit 0 found, 2 no such asset, 1 the input is not a release list (an error page,
a captive portal, a truncated body).
"""

import json
import re
import sys


def main():
    try:
        releases = json.load(sys.stdin)
    except ValueError:
        return 1
    if not isinstance(releases, list) or not all(isinstance(r, dict) for r in releases):
        return 1
    wanted = re.compile(sys.argv[1])
    for release in releases:
        if release.get("draft") or release.get("prerelease"):
            continue
        for asset in release.get("assets") or []:
            if wanted.fullmatch(asset.get("name") or ""):
                digest = asset.get("digest") or ""
                sha = digest.removeprefix("sha256:") if digest.startswith("sha256:") else ""
                print(release["tag_name"], asset["browser_download_url"], sha, sep="\t")
                return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
