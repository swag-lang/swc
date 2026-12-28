#!/usr/bin/env python3
"""Check the Pixel processing matrix against the generated Image API."""

import argparse
import re
import runpy
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
MATRIX = ROOT / "docs/design/gpu/pixel-coverage.md"
MATRIX_ENTRY = re.compile(
    r"`(?P<name>Image\.\w+)`(?: \((?P<annotation>\d+ overloads(?:, Windows)?|Windows)\))?"
)


def matrix_operations() -> tuple[dict[str, int], set[str]]:
    overloads = {}
    windows_only = set()
    for entry in MATRIX_ENTRY.finditer(MATRIX.read_text(encoding="utf-8")):
        name = entry["name"]
        if name in overloads:
            raise ValueError(f"{name} appears more than once in the Pixel coverage matrix")
        annotation = entry["annotation"] or ""
        count = re.match(r"\d+", annotation)
        overloads[name] = int(count[0]) if count else 1
        if annotation.endswith("Windows"):
            windows_only.add(name)
    return overloads, windows_only


def documented_operations(page: Path) -> dict[str, int]:
    audit = runpy.run_path(str(ROOT / "tools/help/audit-api-html.py"))
    plain_text = audit["plain_text"]
    html = page.read_text(encoding="utf-8")
    overloads = {}
    for item in audit["API_ITEM_RE"].finditer(html):
        name = plain_text(item["name"])
        if item["kind"] != "func" or not name.startswith("Image."):
            continue

        method = name.removeprefix("Image.")
        declaration = re.compile(
            rf"^(?:#\[[^]]*\]\s*)*(?:func|mtd)\s+(?:const\s+)?{re.escape(method)}\s*[(!]"
        )
        signatures = audit["CODE_BLOCK_RE"].findall(item["body"])
        count = sum(bool(declaration.match(plain_text(signature))) for signature in signatures)
        if not count or name in overloads:
            raise ValueError(f"could not identify the signatures for {name} in {page}")
        overloads[name] = count

    if not overloads:
        raise ValueError(f"{page} contains no generated Image API")
    return overloads


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("api", type=Path, help="generated std.pixel.html")
    parser.add_argument("--os", choices=("linux", "windows"),
                        default="windows" if sys.platform == "win32" else "linux",
                        help="target OS of the generated page (defaults to the host)")
    args = parser.parse_args()
    try:
        expected, windows_only = matrix_operations()
        actual = documented_operations(args.api)
    except (OSError, ValueError) as error:
        parser.error(str(error))

    if args.os == "linux":
        expected = {name: count for name, count in expected.items() if name not in windows_only}

    problems = []
    for name in sorted(actual.keys() - expected.keys()):
        if name in windows_only:
            problems.append(f"{name} appears in the Linux API and the matrix marks it Windows-only.")
        else:
            problems.append(f"Add {name} to the Pixel coverage matrix.")
    for name in sorted(expected.keys() - actual.keys()):
        problems.append(f"{name} appears in the Pixel coverage matrix but is absent from the API.")
    for name in sorted(expected.keys() & actual.keys()):
        if actual[name] != expected[name]:
            problems.append(f"{name} has {actual[name]} API signatures and the matrix lists {expected[name]}.")

    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1

    print(f"Pixel coverage matrix matches {len(actual)} public Image operations ({sum(actual.values())} signatures).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
