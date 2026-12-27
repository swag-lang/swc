#!/usr/bin/env python3
"""Check or update the checked-in SPIR-V fixtures with SPIRV-Tools."""

import argparse
from pathlib import Path
import re
import struct
import subprocess
import tempfile


HEADER = re.compile(r'^; SPIR-V (1\.\d+)\n; Generator word: (0x[0-9a-f]+)\n; ID bound: (\d+)\n')


def assemble(source, output):
    header = HEADER.match(source.read_text(encoding="utf-8"))
    version = header[1] if header else "1.6"
    subprocess.run(
        ["spirv-as", "--target-env", f"spv{version}", "--preserve-numeric-ids", source, "-o", output],
        check=True,
    )
    binary = bytearray(output.read_bytes())
    if header:
        generator, bound = int(header[2], 16), int(header[3])
        actual_bound = struct.unpack_from("<I", binary, 12)[0]
        if actual_bound > bound:
            raise ValueError(f"{source.name} requires an ID bound of at least {actual_bound}")
        struct.pack_into("<II", binary, 8, generator, bound)
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="Update the binaries instead of comparing them.")
    parser.add_argument("sources", nargs="*", type=Path, help="Assembly files. The default checks all fixtures.")
    options = parser.parse_args()
    fixtures = Path(__file__).resolve().parent
    sources = options.sources or sorted(path for folder in ("spirv", "spv") for path in (fixtures / folder).glob("*.spvasm"))
    differences = []
    with tempfile.TemporaryDirectory() as directory:
        assembled = Path(directory) / "fixture.spv"
        for source in sources:
            binary = assemble(source, assembled)
            target = source.with_suffix(".spv")
            if options.write:
                target.write_bytes(binary)
            elif not target.is_file() or binary != target.read_bytes():
                differences.append(target)
    if differences:
        for target in differences:
            print(f"Fixture differs: {target}")
        return 1
    print(f"{'Wrote' if options.write else 'Verified'} {len(sources)} SPIR-V fixtures.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
