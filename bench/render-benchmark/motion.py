"""Reproduce the Prism GI camera campaign. See motion.md for the protocol."""
import argparse
import csv
import hashlib
import json
import math
import os
import statistics
import subprocess
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "std/modules/prism/tests/fixtures/glb"
SAMPLES = ROOT.parent / "filesamples/samples/scene3d"
SUN = "-solar-hour 12"
DARK = "-environment-intensity 0 -exposure "
GATHER = ("screen probe placement", "adaptive final gather", "gather cell refresh",
          "screen probe spatial filter", "gather history")
# Frame and center of a 32 x 32 region selected before the fixes.
PATCHES = {
    ("CarConcept", "Travel"): (31, 432, 336),
    ("ChronographWatch", "Travel"): (31, 304, 208),
    ("ChronographWatch", "Turn"): (22, 816, 304),
    ("DiffuseTransmissionPlant", "Turn"): (14, 752, 400),
    ("PlaysetLightTest", "Travel"): (30, 144, 304),
    ("ABeautifulGame", "Travel"): (31, 400, 304),
    ("salon-cove", "Turn"): (31, 100, 214),
    ("pbr-material-gallery", "Travel"): (31, 492, 340),
    ("namaqualand", "Travel"): (31, 116, 75),
}


@dataclass(frozen=True)
class View:
    name: str
    file: Path
    camera: int = 0
    options: str = ""
    yaw: int = 0

    def motions(self):
        return ("Turn",) if self.yaw else ("Turn", "Travel")

    def arguments(self, motion):
        if self.yaw:
            angle = math.radians(self.yaw)
            target = [-12 - math.sin(angle), 6.3, 5 - math.cos(angle)]
            path = ["1344", "1184", "48", "-target", *map(str, target), "-distance", "1",
                    "-radius", "30", "-yaw", str(self.yaw), "-pitch", "0", "-fov", "55",
                    "-motion-frames", "48", "-motion-yaw", "-1.5" if self.yaw == 345 else "1.5"]
        else:
            travel = "0.002" if self.name == "namaqualand" else "0.006"
            path = ["960", "540", "64", "-camera-index", str(self.camera), "-motion-frames", "32"]
            path += ["-motion-yaw", "1.0"] if motion == "Turn" else ["-motion-travel", travel]
        return path + ["-quality", "High", "-gi", "true", "-render-scale", "0.5",
                       "-motion", motion, *self.options.split()]


def views(samples=None, local=None):
    for options, names in [
        ("", "periscope-black periscope-silver light-well-oculus forge-mirror salon-cove"),
        (SUN, "courtyard-porch"),
        (SUN + " -exposure 0.3", "canopy-single canopy-amberfirst canopy-cyanfirst"),
        (DARK + "1", "duo-blue duo-amber duo-split dye-honey dye-dense dye-ocean shade-cool shade-warm"),
        (DARK + "4", "hall-pin"),
        (DARK + "6", "relay-silver relay-gold uplink-gold uplink-silver arcade-glow arcade-gold"),
    ]:
        for name in names.split():
            yield View(name, FIXTURES / (name + ".glb"), 0, options)
    for name in ("pbr-material-gallery", "transparency-lighting", "transparency-intersection",
                 "transparency-layering", "transparency-mask"):
        yield View(name, FIXTURES / (name + ".glb"), -1)
    if samples:
        yield View("transmission-test", samples / "transmission-test.glb")
        yield View("namaqualand", samples / "namaqualand.glb", 0, SUN)
        park = samples / "car-park-large-scene.glb"
        yield View(park.stem, park, -1, SUN)
        yield View("car-park-close", park, -1,
                   SUN + " -target 0 0.8 0 -distance 12 -radius 55 -yaw -15 -pitch 16 -fov 55")
        for name, camera in [("ABeautifulGame", 0), ("PlaysetLightTest", 1), ("CarConcept", 0),
                             ("DiffuseTransmissionPlant", 2), ("ChronographWatch", 0)]:
            yield View(name, samples / "Prism/ComparisonInputs" / (name + ".glb"), camera)
    if local:
        for yaw in (345, 285):
            yield View(f"Sponza{yaw}", local / "crytek-sponza.glb", -1, SUN, yaw)
        bistro = local / "amazon-lumberyard-bistro-exterior.glb"
        yield View("BistroResident", bistro, 0, SUN + " -load Streamed")
        yield View("Bistro", bistro, 0, SUN + " -defer-meshes true")


def mae(values):
    return float(np.abs(values).mean())


def local_checks(name, motion, read):
    values = {}
    if (name, motion) in PATCHES:
        frame, x, y = PATCHES[name, motion]
        error = read("move", frame) - read("settled", frame)
        patch = error[y-16:y+16, x-16:x+16]
        values.update(patch=mae(patch), patchBias=float(patch.mean()))

    def light(frame, part="move"):
        return read(part, frame, rgb=True) @ np.array([.2126, .7152, .0722], np.float32)

    if motion == "Turn":
        if name.startswith("periscope-"):
            seam = (light(30) - light(30, "settled"))[480:, 140:220]
            values.update(peak=int((seam > 60).sum()), seam=mae(seam))
        if name.startswith("duo-"):
            error = light(30) - light(30, "settled")
            values.update(corner=error[6:26, :9].mean() - error[30:50, :9].mean(),
                          pillar=error[190:218, 1:12].mean())
        if name in ("relay-silver", "uplink-gold", "salon-cove"):
            stripes = []
            for frame in (22, 23):
                line = light(frame)[180:320, 8:108].mean(0)
                stripes.append(mae(line[16:-16] - (line[:-32] + line[32:]) * .5))
            values["stripe"] = statistics.mean(stripes)
    elif name.startswith("dye-"):
        for frame, x in [(15, 918), (23, 888)]:
            line = light(frame)[:64, x-1:x+12].mean(0)
            values[f"stripe{frame}"] = mae(line[1:-1] - (line[:-2] + line[2:]) * .5)
    elif name.startswith("shade-"):
        values["corner"] = (light(23) - light(23, "settled"))[:64, 880:944].mean()
    if name in ("pbr-material-gallery", "transparency-lighting", "transmission-test",
                "car-park-large-scene", "car-park-close", "namaqualand"):
        end = read("stop", 80)
        clear = Image.fromarray(end.astype(np.uint8)).filter(ImageFilter.MaxFilter(13))
        last = read("move", 31)
        values.update(trails=int(((np.asarray(clear) <= 16) & (last > 45)).sum()),
                      drift=(last - end).mean(), gray=(last - end)[320:384, 192:256].mean())
    return values


def moving_frames(view):
    step = 12 if view.yaw else 8
    return [i - offset for i in range(step, step * 5, step) for offset in (2, 1)]


def replay_error(first, current, view):
    """Compare identical camera poses across independent launches of one driver."""
    errors = []
    for frame in moving_frames(view):
        name = f"f.move.{frame}.png"
        with Image.open(first / name) as a, Image.open(current / name) as b:
            if a.size != b.size:
                raise ValueError(f"Different replay sizes for {name}")
            errors.append(mae(np.asarray(a.convert("L"), dtype=np.float32) -
                              np.asarray(b.convert("L"), dtype=np.float32)))
    return round(statistics.mean(errors), 4)


def measure(directory, view, motion):
    log = (directory / "log.txt").read_text(encoding="utf-8").splitlines()
    line = next((line for line in log if line.startswith("motion ")), None)
    if not line:
        raise ValueError(f"No motion timings in {directory}")
    timing = json.loads(line[7:])["moving"]
    passes = timing["passes"]
    width, height = (1344, 1184) if view.yaw else (960, 540)

    def read(part, index, rgb=False):
        with Image.open(directory / f"f.{part}.{index}.png") as image:
            if image.size != (width, height):
                raise ValueError(f"Unexpected image size in {directory}")
            return np.asarray(image.convert("RGB" if rgb else "L"), dtype=np.float32)

    frames = moving_frames(view)
    settled = [read("settled", k) for k in frames]
    error = np.stack([read("move", k) - ref for k, ref in zip(frames, settled)])
    edge = error[:, :, -width//6:] if motion == "Travel" or view.yaw == 345 else error[:, :, :width//6]
    end = read("stop", 80)
    values = dict(gpu=timing["gpu"]["median"], p95=timing["gpu"]["p95"], cpu=timing["cpu"]["median"],
                  gather=sum(passes[k]["median"] for k in GATHER),
                  upscale=passes["temporal upscale"]["median"], error=mae(error),
                  variation=mae(error[1::2] - error[::2]), edge=mae(edge),
                  edgevar=mae(edge[1::2] - edge[::2]), bias=error.mean(),
                  still=mae(np.diff([read("still", k) for k in range(12)], axis=0)),
                  mean=np.mean([frame.mean() for frame in settled]), repeat=mae(end - settled[-1]))
    for k in (1, 4, 8, 16, 32):
        values[f"stop{k}"] = mae(read("stop", k) - end)
    values.update(local_checks(view.name, motion, read))
    if not all(math.isfinite(v) for v in values.values()) or values["gpu"] <= 0 or values["p95"] <= 0:
        raise ValueError(f"Invalid timings or metrics in {directory}")
    result = {key: round(float(value), 4) for key, value in values.items()}
    completed = next((line for line in log if line.startswith("ok ")), "")
    for field in completed.split():
        name, _, value = field.partition("=")
        if name == "load_frames":
            result[name] = int(value)
            break
    return result


# Absolute floor in display levels, pixels or milliseconds and relative tolerance.
LIMITS = {
    "mean": (1., .03), "error": (.10, .05), "variation": (.10, .05), "edge": (.15, .05),
    "edgevar": (.15, .05), "bias": (.10, .05), "still": (.02, .10),
    "stop8": (.10, .05), "stop32": (.10, .05), "repeat": (.10, .05),
    "patch": (.5, .05), "patchBias": (.5, .05), "seam": (.5, .05),
    "peak": (0, .05), "corner": (.5, .05), "pillar": (.5, .05),
    "stripe": (.03, .10), "stripe15": (.1, .10), "stripe23": (.1, .10),
    "drift": (.2, .05), "gray": (.5, .05), "trails": (2, .10),
    "gpu": (.25, .10), "p95": (.5, .15), "gather": (.05, .10), "replay": (.05, .10),
}


def regressions(base, result):
    if base["sha256"] != result["sha256"]:
        raise ValueError(f"Different GLB for {result['scene']}")
    for key, (floor, fraction) in LIMITS.items():
        if key not in result or (key == "replay" and key not in base):
            continue
        before, after = abs(float(base[key])), abs(result[key])
        if not math.isfinite(before):
            raise ValueError(f"Invalid baseline for {key}")
        increase = abs(after - before) if key == "mean" else after - before
        if increase > max(floor, fraction * before):
            yield f"{key} {base[key]} -> {result[key]}"


def write_csv(path, rows):
    with path.open("w", newline="", encoding="utf-8") as file:
        fields = list(dict.fromkeys(key for row in rows for key in row))
        writer = csv.DictWriter(file, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def input_problem(view, motion, hashes, baseline):
    actual = hashes.get(view.file)
    if actual is None:
        return f"Missing file {view.file}"
    if baseline is not None:
        row = baseline.get((view.name, motion))
        if row is None:
            return f"Missing baseline for {view.name} {motion}"
        if row["sha256"] != actual:
            return f"Different GLB for {view.name} {motion}: {view.file} (expected {row['sha256']}, got {actual})"
    return None


def capture(driver, directory, cache, view, motion, timeout=900):
    directory.mkdir(parents=True)
    cache = cache.resolve()
    cache.mkdir(parents=True, exist_ok=True)
    cache_variable = "LOCALAPPDATA" if os.name == "nt" else "TMPDIR"
    environment = dict(os.environ, **{cache_variable: str(cache)})
    command = [str(driver.resolve()), str(view.file.resolve()), str(directory / "f.png"),
               *view.arguments(motion)]
    (directory / "command.json").write_text(json.dumps(command, indent=2), encoding="utf-8")
    print(directory, flush=True)
    with (directory / "log.txt").open("wb") as log:
        subprocess.run(command, env=environment, stdout=log, stderr=subprocess.STDOUT,
                       check=True, timeout=timeout)
    return measure(directory, view, motion)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--driver", type=Path, help="Release prismbench executable")
    parser.add_argument("--output", type=Path, help="New directory for captures and CSV files")
    compare = parser.add_mutually_exclusive_group()
    compare.add_argument("--baseline", type=Path, help="Earlier metrics.csv")
    compare.add_argument("--reference", type=Path, help="Run this driver alongside the candidate")
    parser.add_argument("--samples", type=Path, nargs="?", const=SAMPLES, help="Include the eight external GLBs")
    parser.add_argument("--local", type=Path, nargs="?", const=SAMPLES, help="Include Sponza and Bistro")
    parser.add_argument("--scene", action="append", help="View name, repeat to select more than one")
    parser.add_argument("--motion", choices=("Turn", "Travel"))
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--timeout", type=int, default=900, help="Seconds allowed per capture")
    parser.add_argument("--keep-going", action="store_true", help="Record unavailable or failed paths and run the rest")
    inspect = parser.add_mutually_exclusive_group()
    inspect.add_argument("--list", action="store_true")
    inspect.add_argument("--preflight", action="store_true", help="Check the requested GLBs without running a driver")
    args = parser.parse_args()
    jobs = [(view, motion) for view in views(args.samples, args.local)
            if not args.scene or view.name in args.scene
            for motion in view.motions() if not args.motion or motion == args.motion]
    missing = set(args.scene or []) - {view.name for view, _ in jobs}
    if not jobs or missing:
        parser.error(f"No matching path for {sorted(missing)}. Check --samples, --local and --motion.")
    if args.list:
        for view, motion in jobs:
            print(view.name, motion, view.file, *view.arguments(motion))
        return 0
    drivers = {"candidate": args.driver}
    if args.reference:
        drivers["reference"] = args.reference
    if not args.preflight:
        if not args.driver or not args.output or args.repeat < 1 or args.timeout < 1:
            parser.error("Provide --driver, --output, a positive repeat count and a positive timeout")
        for path in drivers.values():
            if not path.is_file():
                parser.error(f"Missing file {path}")
    files = {view.file for view, _ in jobs}
    hashes = {path: digest(path) for path in files if path.is_file()}
    baseline = None
    if args.baseline:
        baseline = {}
        with args.baseline.open(encoding="utf-8-sig", newline="") as file:
            for row in csv.DictReader(file):
                key = row["scene"], row["motion"]
                if key in baseline:
                    parser.error(f"Duplicate baseline for {key}")
                baseline[key] = row
    if args.preflight:
        available = 0
        for view, motion in jobs:
            problem = input_problem(view, motion, hashes, baseline)
            if problem:
                print(f"UNAVAILABLE {view.name} {motion}: {problem}")
            else:
                available += 1
                print(f"READY {view.name} {motion}: {view.file}")
        print(f"{available}/{len(jobs)} paths ready; {len(hashes)}/{len(files)} GLBs present")
        return int(available != len(jobs))

    coverage = {}
    for view, motion in jobs:
        problem = input_problem(view, motion, hashes, baseline)
        if problem and not args.keep_going:
            parser.error(problem)
        coverage[view.name, motion] = dict(scene=view.name, motion=motion,
                                           status="unavailable" if problem else "pending", reason=problem or "")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    (output / "drivers.json").write_text(json.dumps({key: digest(path) for key, path in drivers.items()}))
    coverage_file = output / "coverage.csv"
    write_csv(coverage_file, coverage.values())
    results = {label: [] for label in drivers}
    samples = []
    failures = []
    for index, (view, motion) in enumerate(jobs):
        outcome = coverage[view.name, motion]
        if outcome["status"] == "unavailable":
            continue
        runs = {label: [] for label in drivers}
        info = dict(scene=view.name, motion=motion, sha256=hashes[view.file])
        for number in range(args.repeat):
            order = list(drivers)
            if (index + number) % 2:
                order.reverse()
            for label in order:
                directory = output / label / view.name / motion / str(number)
                try:
                    values = capture(drivers[label], directory, output / "cache" / label, view, motion,
                                     timeout=args.timeout)
                    if number:
                        values["replay"] = replay_error(directory.parent / "0", directory, view)
                except (subprocess.SubprocessError, OSError, ValueError) as error:
                    if not args.keep_going:
                        raise
                    outcome.update(status="capture_failed", reason=f"{label} run {number}: {error}")
                    print(f"CAPTURE FAILED {view.name} {motion}: {outcome['reason']}", flush=True)
                    break
                runs[label].append(values)
                samples.append(dict(**info, driver=label, run=number, **values))
                write_csv(output / "runs.csv", samples)
            if outcome["status"] == "capture_failed":
                break
            if args.reference:
                candidate_frames = runs["candidate"][-1].get("load_frames")
                reference_frames = runs["reference"][-1].get("load_frames")
                if None not in (candidate_frames, reference_frames) and candidate_frames != reference_frames:
                    print(f"WARNING {view.name} {motion} run {number}: "
                          f"load_frames candidate={candidate_frames} reference={reference_frames}", flush=True)
        if outcome["status"] == "capture_failed":
            write_csv(coverage_file, coverage.values())
            continue
        for label, records in runs.items():
            summary = {k: statistics.median(r[k] for r in records) for k in records[0] if k != "load_frames"}
            if len(records) > 1:
                summary["replay"] = statistics.median(r["replay"] for r in records[1:])
            results[label].append(dict(**info, **summary))
            write_csv(output / ("metrics.csv" if label == "candidate" else "reference.csv"), results[label])
        if args.reference or args.baseline:
            base = results["reference"][-1] if args.reference else baseline[view.name, motion]
            for change in regressions(base, results["candidate"][-1]):
                failures.append(f"{view.name} {motion} {change}")
                print("REGRESSION", failures[-1], flush=True)
        outcome["status"] = "complete"
        write_csv(coverage_file, coverage.values())

    (output / "regressions.txt").write_text("\n".join(failures), encoding="utf-8")
    complete = sum(row["status"] == "complete" for row in coverage.values())
    print(f"{complete}/{len(jobs)} paths complete, {len(samples)} runs, {len(failures)} flagged metrics")
    return int(complete != len(jobs) or bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
