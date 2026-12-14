"""Refresh the Scope pictures of the Silence charter from the golden renders.

The pictures in docs/design/silence/imgs/ named below are the golden images written by
bin/apps/modules/swagscope/src/tests/cases/golden/charter.swg (and the home golden), so they
cannot drift from the implementation. Run the goldens first, then this script:

    python3 tools/tool.py apps test swagscope --test-file charter.swg --test-tag golden -bc release
    python3 tools/design/refresh-charter-images.py

The script copies each golden to its charter name and fails loudly, copying nothing, when one is
missing. Pass --check to compare instead of copy (exit 1 when a charter picture differs).
"""

import argparse
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[2]
GOLDENS = ROOT / "bin" / "apps" / "modules" / "swagscope" / "src" / "tests" / "goldens"
IMAGES = ROOT / "docs" / "design" / "silence" / "imgs"

# Charter picture -> golden it is copied from.
PICTURES = {
    "scope.explorer.mixed.png": "charter.scope.explorer.mixed.png",
    "scope.explorer.mixed.paper.png": "charter.scope.explorer.mixed.paper.png",
    "scope.explorer.films.png": "charter.scope.explorer.films.png",
    "scope.explorer.music.png": "charter.scope.explorer.music.png",
    "scope.explorer.album.png": "charter.scope.explorer.album.png",
    "scope.explorer.album.paper.png": "charter.scope.explorer.album.paper.png",
    "scope.explorer.photos.png": "charter.scope.explorer.photos.png",
    "scope.archive.png": "charter.scope.archive.png",
    "scope.archive.paper.png": "charter.scope.archive.paper.png",
    "scope.home.png": "charter.scope.home.png",
    "scope.home.paper.png": "home.paper.png",
    "scope.chain.paper.png": "charter.scope.chain.paper.png",
    "scope.vacant.png": "charter.scope.vacant.png",
}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--check", action="store_true", help="compare without copying")
    args = parser.parse_args()

    missing = [source for source in PICTURES.values() if not (GOLDENS / source).is_file()]
    if missing:
        print("refresh-charter-images: missing golden image(s), run the goldens first:", file=sys.stderr)
        for source in missing:
            print("  " + str(GOLDENS / source), file=sys.stderr)
        return 1

    different = 0
    for target, source in PICTURES.items():
        src, dst = GOLDENS / source, IMAGES / target
        if args.check:
            if not dst.is_file() or src.read_bytes() != dst.read_bytes():
                print("differs: " + target)
                different += 1
        else:
            shutil.copyfile(src, dst)
            print("%s <- %s" % (target, source))
    return 1 if different else 0


if __name__ == "__main__":
    sys.exit(main())
