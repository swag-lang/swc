"""Measure Pixel on the Avocado maps without loading a renderer."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bands", nargs="+", type=int, help="compare band counts for large color images")
    sizes = parser.add_mutually_exclusive_group()
    sizes.add_argument("--sweep", action="store_true", help="measure color cases from 2048 to 4096 in steps of 256")
    sizes.add_argument("--rgba", action="store_true", help="only measure BC5 and BC4 from RGBA8 at 4096 and 2048")
    sizes.add_argument("--large", action="store_true", help="also measure tiled 4096 color inputs")
    options = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    fixture = root / "apps/modules/swagscope/tests/fixtures/glb/avocado.glb"
    compiler = root / "tools/compiler/swc/.output/release" / ("swc.exe" if sys.platform == "win32" else "swc")
    data = fixture.read_bytes()
    length, kind = struct.unpack_from("<I4s", data, 12)
    assert kind == b"JSON"
    doc = json.loads(data[20:20 + length])
    assert data[24 + length:28 + length] == b"BIN\0"
    with tempfile.TemporaryDirectory() as tmp:
        args = []
        for index in (1, 2):
            image = doc["images"][index]
            view = doc["bufferViews"][image["bufferView"]]
            start = 28 + length + view.get("byteOffset", 0)
            path = Path(tmp) / f"{index}.png"
            path.write_bytes(data[start:start + view["byteLength"]])
            args.extend(["--run-arg", str(path)])
        command = [str(compiler), "run", "-f", "bench/bc45-benchmark/bc45.swgs",
                   "-e", "native", "-bc", "release", *args]
        if options.rgba:
            command.extend(["--run-arg", "rgba"])
        elif options.sweep:
            command.extend(["--run-arg", "sweep"])
        elif options.large:
            command.extend(["--run-arg", "large"])
        if not options.bands:
            return subprocess.call(command, cwd=root)
        for count in options.bands:
            if count <= 0:
                parser.error("band counts must be positive")
            print(f"bands={count}", flush=True)
            result = subprocess.call([*command, "--tag", f"Pixel.ChannelBands:u32={count}"], cwd=root)
            if result:
                return result
        return 0


if __name__ == "__main__":
    sys.exit(main())
