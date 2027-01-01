"""Measure Pixel on the Avocado maps without loading a renderer."""
import argparse
import json
import statistics
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--profile", action="store_true", help="report 2048 stage medians separately")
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
        if not options.profile:
            return subprocess.call(command, cwd=root)
        run = subprocess.run([*command, "--tag", "Pixel.ProfileChannels"], cwd=root,
                             stdout=subprocess.PIPE, text=True)
        groups = {}
        for line in run.stdout.splitlines():
            if line.startswith("channel_ns "):
                _, channels, stride, *values = line.split()
                groups.setdefault((channels, stride), []).append(list(map(int, values)))
            elif "gpu_p50" not in line and "gpu_first" not in line:
                print(line)
        if run.returncode:
            return run.returncode
        if len(groups) != 6 or any(len(rows) != 21 for rows in groups.values()):
            raise RuntimeError("Missing channel profiling samples")
        for (channels, stride), rows in groups.items():
            stages = [round(statistics.median(column) / 1000) for column in zip(*rows[1:])]
            print(f"channels={channels} stride={stride} pack_record_submitWait_read_us={stages}")
        return 0


if __name__ == "__main__":
    sys.exit(main())
