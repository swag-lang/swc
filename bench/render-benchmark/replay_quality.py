"""Replay a frozen Prism comparison without updating its models or reference captures."""

import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from PIL import Image, ImageChops, ImageStat


def digest(path):
    with path.open("rb") as stream:
        result = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
        return result.hexdigest()


def verify(root):
    count = 0
    for line in (root / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        expected, name = line.split("  ", 1)
        path = (root / name).resolve()
        if not path.is_relative_to(root) or digest(path) != expected:
            raise ValueError(f"Archive mismatch: {name}")
        count += 1
    if not count:
        raise ValueError("Empty archive manifest")
    print(f"Verified {count} files", flush=True)


def error(a, b):
    with Image.open(a) as first, Image.open(b) as second:
        if first.size != second.size:
            raise ValueError(f"Image size mismatch: {a} and {b}")
        delta = ImageChops.difference(first.convert("RGB"), second.convert("RGB"))
        return sum(ImageStat.Stat(delta).mean) / 3


def build(repo, work, source):
    # Keep compiler intermediates and the executable out of the frozen archive.
    shutil.copytree(source / "src", work / "src")
    shutil.copyfile(source / "module.swg", work / "module.swg")
    compiler = repo / "tools/compiler/swcs/.output/release/swcs.exe"
    command = [compiler, "build", "-d", work / "src", "--module-file", work / "module.swg",
               "-n", "bistrobench", "-bc", "release", "--out-dir", work / "out",
               "--work-dir", work / "work"]
    subprocess.run(command, cwd=work, env=dict(os.environ, SWAG_PATH=str(repo / "bin")), check=True)
    return work / "out/bistrobench.exe"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--repo", type=Path, default=Path.cwd(), help="swc checkout")
    parser.add_argument("--verify-only", action="store_true")
    parser.add_argument("--scene", action="append", help="Repeat to narrow the 59 views")
    parser.add_argument("--max-increase", type=float, help="Fail above this increase in mean RGB error")
    args = parser.parse_args()
    root = args.archive.resolve()
    repo = args.repo.resolve()
    verify(root)
    inputs = root / "protocols/Night/Inputs"
    baseline = root / "reports/bilan-2026-12-16"
    config = json.loads((inputs / "comparison-inputs.json").read_text(encoding="utf-8"))
    with (baseline / "mesures.csv").open(encoding="utf-8-sig", newline="") as stream:
        rows = list(csv.reader(stream))[1:]
    views = {row[0]: row for row in rows}
    if len(views) != 59 or len(rows) != len(views):
        raise ValueError("Incomplete comparison matrix")
    selected = args.scene or list(views)
    for name in selected:
        if name not in views:
            parser.error(f"Unknown scene: {name}")
        old = error(baseline / (name + ".png"), baseline / views[name][6])
        if abs(old - float(views[name][2])) > 0.006:
            raise ValueError(f"Baseline score mismatch: {name}")
    if args.verify_only:
        print(f"Verified {len(selected)} scores")
        return

    work = Path(tempfile.mkdtemp(prefix="prism-replay-")).resolve()
    print(f"Results: {work}", flush=True)
    exe = build(repo, work, root / "protocols/IntelVulkanMaterials/light-analysis")
    revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()
    hdr = inputs / config["reference_hdr"]["name"]
    width, height = config["resolution"]
    failed = []
    with (work / "scores.csv").open("w", newline="", encoding="utf-8") as stream:
        writer = csv.writer(stream)
        writer.writerow(["scene", "revision", "baseline_mae", "current_mae", "increase", "vs_baseline_mae"])
        for name in selected:
            scene = config["scenes"][name]
            output = work / (name + ".png")
            command = [exe, inputs / scene["input"], output, width, height, 48, "-camera-index",
                       scene["camera_id"], "-environment", hdr, "-environment-intensity",
                       0 if isinstance(scene["lights"], list) else 1, "-background-mode", "Color",
                       "-background", 0.055, 0.055, 0.055, 1, "-screen-space", "true", "-gi", "true",
                       "-anti-aliasing", "true", "-samples", 1, "-tone-mapper", "PbrNeutral",
                       "-local-strength", 0]
            with output.with_suffix(".log").open("wb") as log:
                subprocess.run(list(map(str, command)), cwd=work, stdout=log, stderr=subprocess.STDOUT,
                               check=True, timeout=240)
            ref = baseline / views[name][6]
            previous = baseline / output.name
            old, new = error(previous, ref), error(output, ref)
            change = new - old
            writer.writerow([name, revision, old, new, change, error(previous, output)])
            stream.flush()
            print(f"{name}: {old:.3f} -> {new:.3f} ({change:+.3f})", flush=True)
            if args.max_increase is not None and change > args.max_increase:
                failed.append(name)
    if failed:
        raise SystemExit("Exceeded error increase: " + ", ".join(failed))


if __name__ == "__main__":
    main()
