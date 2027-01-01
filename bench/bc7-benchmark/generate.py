"""Generate a deterministic RGBA PNG for the BC7 benchmark, using only Python's standard library."""

import argparse
from pathlib import Path
import struct
import zlib


def chunk(kind, data):
    payload = kind + data
    return struct.pack(">I", len(data)) + payload + struct.pack(">I", zlib.crc32(payload))


def generate(path, size, alpha):
    compressor = zlib.compressobj(level=6)
    compressed = bytearray()
    for y in range(size):
        row = bytearray([0])  # PNG filter: none.
        for x in range(size):
            noise = ((x * 37) ^ (y * 71) ^ (x * y * 3)) & 15
            row.extend(((x // 8 + y // 23 + noise) & 255,
                        (y // 7 + x // 19 + 2 * noise) & 255,
                        ((x // 13) ^ (y // 11) ^ (noise * 3)) & 255,
                        0 if alpha and (x // 17 + y // 19) % 4 == 0 else 255))
        compressed.extend(compressor.compress(row))
    compressed.extend(compressor.flush())
    header = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    with path.open("xb") as output:
        output.write(b"\x89PNG\r\n\x1a\n")
        output.write(chunk(b"IHDR", header))
        output.write(chunk(b"IDAT", compressed))
        output.write(chunk(b"IEND", b""))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="new PNG file; existing files are not overwritten")
    parser.add_argument("--size", type=int, default=2048, help="image width and height (default: 2048)")
    parser.add_argument("--alpha", action="store_true", help="add a binary cutout pattern")
    args = parser.parse_args()
    if not 1 <= args.size <= 8192:
        parser.error("size must be between 1 and 8192")
    generate(args.output, args.size, args.alpha)


if __name__ == "__main__":
    main()
