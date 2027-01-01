"""Measure Pixel on the Avocado maps without loading a renderer."""
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


def main():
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
        return subprocess.call([str(compiler), "run", "-f", "bench/bc45-benchmark/bc45.swgs",
                                "-e", "native", "-bc", "release", *args], cwd=root)


if __name__ == "__main__":
    sys.exit(main())
