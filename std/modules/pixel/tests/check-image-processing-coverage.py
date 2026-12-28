"""Check that the generated Pixel Image API is inventoried for portable processing."""

import argparse
from html.parser import HTMLParser
from pathlib import Path
import re


class ImageMethods(HTMLParser):
    def __init__(self):
        super().__init__()
        self.in_section = False
        self.found = False
        self.methods = set()

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if attributes.get("id") == "Pixel_Image_methods":
            self.found = True
            self.in_section = True
        if self.in_section and tag == "a":
            href = attributes.get("href", "")
            match = re.fullmatch(r"#Pixel_Image_([A-Za-z][A-Za-z0-9_]*?)(?:_\d+)?", href)
            if match:
                self.methods.add(match[1])

    def handle_endtag(self, tag):
        if self.in_section and tag == "table":
            self.in_section = False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("api", type=Path, help="generated std.pixel.html")
    args = parser.parse_args()
    inventory = Path(__file__).with_name("image-processing-coverage.md").read_text(encoding="utf-8")
    image_section = inventory.split("## Image methods\n", 1)[1].split("\n## ", 1)[0]
    groups = [
        re.findall(r"`([A-Za-z][A-Za-z0-9_]*)`", row.split("|", 2)[1])
        for row in image_section.splitlines()
        if row.startswith("| `")
    ]
    reviewed = {method for group in groups for method in group}
    document = ImageMethods()
    document.feed(args.api.read_text(encoding="utf-8"))
    if not document.found or not document.methods:
        parser.exit(1, "The Pixel Image API method table was not found.\n")
    missing = document.methods - reviewed
    stale = reviewed - document.methods
    if missing:
        print(f"Missing inventory rows for {', '.join(sorted(missing))}")
    if stale:
        print(f"Stale inventory rows for {', '.join(sorted(stale))}")
    if missing or stale:
        return 1
    print(f"Inventoried {len(reviewed)} Pixel Image methods")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
