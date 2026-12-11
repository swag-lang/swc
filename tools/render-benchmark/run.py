"""Fetch the pinned 3D scene corpus, render it with Prism and with a reference renderer, and score the difference."""

import argparse
import base64
import hashlib
import html
import json
import math
from pathlib import Path
import platform
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.parse
import urllib.request

import numpy as np

import benchimage


HERE = Path(__file__).parent
MANIFEST = HERE / "scenes.json"
REFERENCE_HARNESS = [HERE / "reference" / "render.cjs", HERE / "reference" / "page.html"]


def load_manifest():
    with MANIFEST.open(encoding="utf-8") as stream:
        return json.load(stream)


def source_url(manifest, relative):
    source = manifest["source"]
    base = source["repository"].replace("https://github.com/", "https://raw.githubusercontent.com/")
    return f"{base}/{source['commit']}/Models/{urllib.parse.quote(relative)}"


def file_sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def text_sha256(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def selected_scenes(manifest, args):
    scenes = manifest["scenes"]
    if args.tier:
        known = {tier["name"] for tier in manifest["tiers"]}
        unknown = set(args.tier) - known
        if unknown:
            raise ValueError(f"unknown tiers: {', '.join(sorted(unknown))}")
        scenes = [scene for scene in scenes if scene["tier"] in args.tier]
    if args.scene:
        known = {scene["name"] for scene in manifest["scenes"]}
        unknown = set(args.scene) - known
        if unknown:
            raise ValueError(f"unknown scenes: {', '.join(sorted(unknown))}")
        scenes = [scene for scene in scenes if scene["name"] in args.scene]
    return scenes


def scene_key(scene):
    return f"{scene['name']}/{scene['variant']}"


def scene_stem(scene):
    return f"{scene['name']}.{scene['variant']}"


def download(url, path, check):
    path.parent.mkdir(parents=True, exist_ok=True)
    partial = path.with_name(path.name + ".part")
    with urllib.request.urlopen(url, timeout=600) as response, partial.open("wb") as stream:
        while chunk := response.read(1 << 20):
            stream.write(chunk)
    problem = check(partial)
    if problem:
        partial.unlink()
        raise ValueError(f"{url}: {problem}")
    partial.replace(path)
    return path


def fetch_sha256(url, path, digest):
    if path.exists() and file_sha256(path) == digest:
        return path
    return download(url, path, lambda file: None if file_sha256(file) == digest else f"unexpected SHA-256 {file_sha256(file)}")


def fetch_checked(manifest, corpus, relative, digest):
    return fetch_sha256(source_url(manifest, relative), corpus / relative, digest)


def prepare(args, manifest):
    scenes = selected_scenes(manifest, args)
    for index, scene in enumerate(scenes, 1):
        for name, digest in scene["files"].items():
            fetch_checked(manifest, args.corpus, f"{scene_key(scene)}/{name}", digest)
        reference = scene.get("reference")
        if reference:
            fetch_checked(manifest, args.corpus, f"{scene['name']}/{reference['file']}", reference["sha256"])
        print(f"[{index}/{len(scenes)}] {scene_key(scene)} ok", flush=True)


# --- Camera -------------------------------------------------------------------------------------------------------
#
# Both renderers receive the same explicit camera, resolved here from the manifest: an orbit camera that turns
# by `yaw` around the world Y axis and rises by `pitch` from the glTF front view (looking along -Z), at
# `distance` from `target`, with a vertical field of view of `verticalFov` degrees. With `"fit": "bounds"`, the
# target is the center of the world-space box of the default scene's meshes, read from the accessor bounds of
# their positions and from their GPU instances, and the distance frames the sphere through the box's corners as Prism.OrbitCamera.fit does.
# A scene's own `camera` entry overrides any of these keys; `target`, `radius` and `distance` replace the fit.

COMPONENT_NORMALIZATION = {5120: (127, -1), 5121: (255, 0), 5122: (32767, -1), 5123: (65535, 0)}


def gltf_document(path):
    """Returns the JSON of a glTF or GLB file, with `binary` holding the GLB's binary chunk if it has one."""
    data = path.read_bytes()
    if data[:4] != b"glTF":
        return json.loads(data)
    length, kind = struct.unpack_from("<II", data, 12)
    if kind != 0x4E4F534A:
        raise ValueError(f"{path}: the first GLB chunk is not JSON")
    document = json.loads(data[20:20 + length])
    if len(data) >= 28 + length:
        binary_length, = struct.unpack_from("<I", data, 20 + length)
        document["binary"] = data[28 + length:28 + length + binary_length]
    return document


def accessor_floats(document, folder, index):
    """Reads a float accessor that is neither sparse nor compressed, as an array of shape (count, components)."""
    accessor = document["accessors"][index]
    view = document["bufferViews"][accessor["bufferView"]]
    if accessor["componentType"] != 5126 or "sparse" in accessor or "extensions" in view:
        raise ValueError(f"accessor {index} is not plain float data")
    buffer = document["buffers"][view["buffer"]]
    data = document["binary"] if "uri" not in buffer else (folder / urllib.parse.unquote(buffer["uri"])).read_bytes()
    components = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}[accessor["type"]]
    stride = view.get("byteStride", 4 * components) // 4
    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    values = np.frombuffer(data, "<f4", count=(accessor["count"] - 1) * stride + components, offset=start)
    return np.lib.stride_tricks.as_strided(values, (accessor["count"], components), (4 * stride, 4)).astype(np.float64)


def node_matrix(node):
    if "matrix" in node:
        return np.array(node["matrix"], dtype=np.float64).reshape(4, 4).T
    x, y, z, w = node.get("rotation", [0, 0, 0, 1])
    rotation = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                         [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                         [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
    matrix = np.eye(4)
    matrix[:3, :3] = rotation * np.array(node.get("scale", [1, 1, 1]))
    matrix[:3, 3] = node.get("translation", [0, 0, 0])
    return matrix


def instance_matrices(document, folder, node):
    """Returns the transforms of the EXT_mesh_gpu_instancing instances of a node, or one identity."""
    attributes = node.get("extensions", {}).get("EXT_mesh_gpu_instancing", {}).get("attributes")
    if not attributes:
        return [np.eye(4)]
    columns = {name: accessor_floats(document, folder, index) for name, index in attributes.items()
               if name in ("TRANSLATION", "ROTATION", "SCALE")}
    count = len(next(iter(columns.values())))
    return [node_matrix({name.lower(): list(values[instance]) for name, values in columns.items()})
            for instance in range(count)]


def scene_bounds(document, folder):
    """Returns the world-space box (min, max) of the meshes of the default scene, or None when it has none.

    Instances of EXT_mesh_gpu_instancing count; morph targets and skins do not move the box.
    """
    nodes = document.get("nodes", [])
    scenes = document.get("scenes", [])
    if scenes:
        roots = scenes[document.get("scene", 0)].get("nodes", [])
    else:
        children = {child for node in nodes for child in node.get("children", [])}
        roots = [index for index in range(len(nodes)) if index not in children]
    corners = np.array([[x, y, z, 1] for x in (0, 1) for y in (0, 1) for z in (0, 1)], dtype=np.float64)
    points = []
    pending = [(root, np.eye(4)) for root in roots]
    while pending:
        index, parent = pending.pop()
        node = nodes[index]
        world = parent @ node_matrix(node)
        pending.extend((child, world) for child in node.get("children", []))
        if "mesh" not in node:
            continue
        for primitive in document["meshes"][node["mesh"]]["primitives"]:
            accessor = document["accessors"][primitive["attributes"]["POSITION"]]
            low, high = np.array(accessor["min"][:3], np.float64), np.array(accessor["max"][:3], np.float64)
            if accessor.get("normalized") and accessor["componentType"] in COMPONENT_NORMALIZATION:
                scale, floor = COMPONENT_NORMALIZATION[accessor["componentType"]]
                low, high = np.maximum(low / scale, floor), np.maximum(high / scale, floor)
            box = np.hstack([np.where(corners[:, :3] > 0, high, low), np.ones((8, 1))])
            for instance in instance_matrices(document, folder, node):
                points.append((box @ (world @ instance).T)[:, :3])
    if not points:
        return None
    points = np.vstack(points)
    return points.min(axis=0), points.max(axis=0)


def resolve_camera(manifest, scene, corpus):
    spec = dict(manifest["camera"])
    spec.update(scene.get("camera", {}))
    fov = math.radians(spec["verticalFov"])
    if "target" in spec:
        target, radius = np.array(spec["target"], np.float64), float(spec["radius"])
    else:
        if spec.get("fit") != "bounds":
            raise ValueError(f"camera of {scene_key(scene)}: give `fit: bounds` or `target` and `radius`")
        entry = corpus / scene_key(scene) / scene["entry"]
        bounds = scene_bounds(gltf_document(entry), entry.parent)
        if bounds is None:
            target, radius = np.zeros(3), 1.0
        else:
            target, radius = (bounds[0] + bounds[1]) / 2, max(float(np.linalg.norm(bounds[1] - bounds[0])) / 2, 1e-4)
    distance = float(spec.get("distance", radius / math.sin(fov / 2) * spec["margin"]))
    yaw, pitch = spec["yaw"], max(-89.0, min(89.0, spec["pitch"]))
    direction = np.array([math.cos(math.radians(pitch)) * math.sin(math.radians(yaw)), math.sin(math.radians(pitch)),
                          math.cos(math.radians(pitch)) * math.cos(math.radians(yaw))])
    far = distance + radius * 2
    return {"target": [round(float(v), 7) for v in target], "radius": round(radius, 7), "distance": round(distance, 7),
            "yaw": yaw, "pitch": pitch, "verticalFov": spec["verticalFov"],
            "eye": [round(float(v), 7) for v in target + direction * distance],
            "near": round(max(distance - radius * 2, far * 0.001), 7), "far": round(far, 7)}


# --- Reference renderer -------------------------------------------------------------------------------------------
#
# The reference images come from the Khronos glTF Sample Viewer engine, unpacked from its npm package and run in
# Playwright's Chromium, with the settings of the manifest's `reference` entry. Each scene is rendered over black
# and over white; the difference recovers its coverage. The cache keeps, per scene, the color over black and the
# coverage, under a key that hashes the scene's files, the camera, the image size, the `reference` entry and the
# harness sources.


def package_url(package):
    name = package["name"]
    return f"https://registry.npmjs.org/{name}/-/{name.split('/')[-1]}-{package['version']}.tgz"


def integrity_problem(path, integrity):
    algorithm, _, expected = integrity.partition("-")
    observed = base64.b64encode(hashlib.new(algorithm, path.read_bytes()).digest()).decode()
    return None if observed == expected else f"unexpected integrity {algorithm}-{observed}"


def prepare_reference(manifest, cache):
    """Unpacks the pinned packages and fetches the pinned files of the reference renderer into the cache."""
    tools = {}
    for package in manifest["reference"]["packages"]:
        folder = cache / "packages" / f"{package['name'].replace('/', '+')}@{package['version']}"
        if not (folder / "package.json").exists():
            with tempfile.TemporaryDirectory(dir=cache) as scratch:
                archive = download(package_url(package), Path(scratch) / "package.tgz",
                                   lambda file: integrity_problem(file, package["integrity"]))
                with tarfile.open(archive) as stream:
                    stream.extractall(scratch, filter="data")
                if folder.exists():
                    shutil.rmtree(folder)
                folder.parent.mkdir(parents=True, exist_ok=True)
                (Path(scratch) / "package").replace(folder)
        tools[package["name"]] = folder
    files = {}
    for entry in manifest["reference"]["files"]:
        files[entry["role"]] = fetch_sha256(entry["url"], cache / "files" / entry["sha256"] / entry["name"], entry["sha256"])
    return tools, files


def reference_key(manifest, scene, camera, width, height):
    harness = [file_sha256(path) for path in REFERENCE_HARNESS]
    return text_sha256({"scene": {key: scene[key] for key in ("name", "variant", "entry", "files")},
                        "camera": camera, "width": width, "height": height,
                        "reference": manifest["reference"], "harness": harness})


def render_references(manifest, scenes, cameras, args):
    """Renders the scenes missing from the reference cache. Returns {scene key: cache folder or error message}."""
    outcome, jobs = {}, []
    for scene in scenes:
        key = scene_key(scene)
        camera = cameras.get(key)
        if not isinstance(camera, dict):
            outcome[key] = f"camera: {camera}"
            continue
        folder = args.cache / "images" / reference_key(manifest, scene, camera, args.width, args.height)
        outcome[key] = folder
        if (folder / "meta.json").exists():
            continue
        jobs.append({"id": len(jobs), "key": key, "model": f"{key}/{scene['entry']}", "folder": folder,
                     "camera": {"eye": camera["eye"], "target": camera["target"],
                                "yfov": math.radians(camera["verticalFov"]), "znear": camera["near"],
                                "zfar": camera["far"]}})
    if not jobs:
        return outcome
    tools, files = prepare_reference(manifest, args.cache)
    with tempfile.TemporaryDirectory(dir=args.cache) as scratch:
        scratch = Path(scratch)
        plan = {"viewer": str(tools["@khronosgroup/gltf-viewer"]), "glMatrix": str(tools["gl-matrix"]),
                "images": str(files["image"].parent), "environment": str(files["environment"]),
                "corpus": str(args.corpus.resolve()), "width": args.width, "height": args.height,
                "settings": manifest["reference"]["settings"], "timeout": args.timeout,
                "jobs": [{"id": job["id"], "model": job["model"], "camera": job["camera"],
                          "black": str(scratch / f"{job['id']}.black.ppm"),
                          "white": str(scratch / f"{job['id']}.white.ppm")} for job in jobs]}
        (scratch / "jobs.json").write_text(json.dumps(plan), encoding="utf-8")
        print(f"reference: rendering {len(jobs)} scenes", flush=True)
        process = subprocess.Popen(["node", str(REFERENCE_HARNESS[0]), str(scratch / "jobs.json")],
                                   stdout=subprocess.PIPE, text=True)
        environment = {"browser": "", "gpu": ""}
        for line in process.stdout:
            words = line.rstrip("\n").split(" ", 2)
            if words[0] == "browser":
                browser, _, gpu = line.rstrip("\n")[len("browser "):].partition(" gpu ")
                environment = {"browser": browser, "gpu": gpu}
                continue
            if words[0] not in ("ok", "error") or len(words) < 2:
                continue
            job = jobs[int(words[1])]
            if words[0] == "error":
                outcome[job["key"]] = words[2] if len(words) > 2 else "failed"
            else:
                black = benchimage.read_netpbm(Path(plan["jobs"][job["id"]]["black"]))
                white = benchimage.read_netpbm(Path(plan["jobs"][job["id"]]["white"]))
                color, coverage = benchimage.coverage_from_mattes(black, white)
                job["folder"].mkdir(parents=True, exist_ok=True)
                benchimage.write_png(job["folder"] / "color.png", color)
                benchimage.write_png(job["folder"] / "coverage.png", coverage)
                job["done"] = True
            print(f"reference: {job['key']} {words[0]}{' ' + words[2] if len(words) > 2 else ''}", flush=True)
        if process.wait() != 0:
            raise RuntimeError(f"the reference renderer exited with code {process.returncode}")
        for job in jobs:
            if job.get("done"):
                meta = {"scene": job["key"], "camera": job["camera"], **environment,
                        "engine": manifest["reference"]["engine"],
                        "packages": [f"{p['name']}@{p['version']}" for p in manifest["reference"]["packages"]]}
                (job["folder"] / "meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
    return outcome


def reference(args, manifest):
    scenes = selected_scenes(manifest, args)
    cameras = resolve_cameras(manifest, scenes, args.corpus)
    outcome = render_references(manifest, scenes, cameras, args)
    failed = {key: value for key, value in outcome.items() if not isinstance(value, Path)}
    for key, message in failed.items():
        print(f"reference: {key} failed: {message}")
    print(f"reference: {len(outcome) - len(failed)} of {len(outcome)} scenes in {args.cache / 'images'}")


def resolve_cameras(manifest, scenes, corpus):
    cameras = {}
    for scene in scenes:
        try:
            cameras[scene_key(scene)] = resolve_camera(manifest, scene, corpus)
        except (OSError, ValueError, KeyError, IndexError) as error:
            cameras[scene_key(scene)] = f"{type(error).__name__}: {error}"
    return cameras


# --- Prism run ----------------------------------------------------------------------------------------------------


def parse_result(line):
    words = line.split()
    if not words:
        return {"status": "error", "stage": "process", "message": "no output"}
    if words[0] == "error":
        return {"status": "error", "stage": words[1] if len(words) > 1 else "", "message": " ".join(words[2:])}
    result = {"status": "ok"}
    for word in words[1:]:
        key, _, value = word.partition("=")
        result[key] = int(value) if value.isdigit() else value
    return result


def camera_arguments(camera):
    return ["-target", *(repr(value) for value in camera["target"]), "-distance", repr(camera["distance"]),
            "-radius", repr(camera["radius"]), "-yaw", repr(camera["yaw"]), "-pitch", repr(camera["pitch"]),
            "-fov", repr(camera["verticalFov"])]


def measure(args, scene, camera, frame):
    """Renders one scene with prismbench into `frame`, a PAM image whose alpha is the coverage."""
    entry = args.corpus / scene_key(scene) / scene["entry"]
    command = [str(args.driver), str(entry), str(frame), str(args.width), str(args.height), str(args.frames),
               *camera_arguments(camera), "-background", "0", "0", "0", "0"]
    try:
        process = subprocess.run(command, capture_output=True, text=True, timeout=args.timeout)
    except subprocess.TimeoutExpired:
        return {"status": "error", "stage": "process", "message": f"timeout after {args.timeout} s"}
    lines = [line for line in process.stdout.splitlines() if line.startswith(("ok", "error"))]
    result = parse_result(lines[-1] if lines else "")
    if process.returncode != 0 and result["status"] == "ok":
        result = {"status": "error", "stage": "process", "message": f"exit code {process.returncode}"}
    if result["status"] == "error" and not result["message"]:
        result["message"] = (process.stderr.strip().splitlines() or [""])[-1]
    return result


def score(manifest, result, frame, reference_folder, output):
    """Computes the metrics of a Prism frame against its reference image and writes the report's images."""
    background = manifest["background"]
    stem = f"{result['scene']}.{result['variant']}"
    images = {}
    if frame is not None:
        rgba = benchimage.read_netpbm(frame)
        prism = benchimage.composite(rgba[:, :, :3], rgba[:, :, 3], background)
        prism_alpha = rgba[:, :, 3]
        images["prism"] = prism
    if reference_folder is not None:
        color = benchimage.read_png(reference_folder / "color.png")
        reference_alpha = benchimage.read_png(reference_folder / "coverage.png")[:, :, 0]
        images["reference"] = benchimage.composite(color, reference_alpha, background)
    if len(images) == 2:
        errors = benchimage.flip(images["reference"], images["prism"])
        images["flip"] = benchimage.heat_map(errors)
        result["metrics"] = {"flip": round(float(errors.mean()), 5),
                             "ssim": round(benchimage.ssim(images["reference"], images["prism"]), 5),
                             "psnr": round(benchimage.psnr(images["reference"], images["prism"]), 3),
                             "iou": round(benchimage.iou(reference_alpha, prism_alpha), 5)}
    for role, image in images.items():
        name = f"{stem}.png" if role == "prism" else f"{stem}.{role}.png"
        benchimage.write_png(output / name, image)
        result.setdefault("files", {})[role] = name


def run(args, manifest):
    scenes = selected_scenes(manifest, args)
    args.output.mkdir(parents=True, exist_ok=True)
    cameras = resolve_cameras(manifest, scenes, args.corpus)

    # The reference renders first: one heavy job at a time.
    references = {}
    if args.cache:
        args.cache.mkdir(parents=True, exist_ok=True)
        references = render_references(manifest, scenes, cameras, args)

    results = []
    with tempfile.TemporaryDirectory(dir=args.output) as scratch:
        for index, scene in enumerate(scenes, 1):
            key = scene_key(scene)
            camera = cameras[key]
            frame = Path(scratch) / f"{scene_stem(scene)}.pam"
            started = time.monotonic()
            if isinstance(camera, dict):
                result = measure(args, scene, camera, frame)
            else:
                result = {"status": "error", "stage": "camera", "message": camera}
            result.update({"scene": scene["name"], "variant": scene["variant"], "tier": scene["tier"],
                           "wall_s": round(time.monotonic() - started, 3)})
            if isinstance(camera, dict):
                result["camera"] = camera
            reference_folder = references.get(key)
            if args.cache:
                result["reference"] = "ok" if isinstance(reference_folder, Path) else reference_folder
            score(manifest, result, frame if result["status"] == "ok" else None,
                  reference_folder if isinstance(reference_folder, Path) else None, args.output)
            results.append(result)
            status = result["status"] if result["status"] == "ok" else f"error {result['stage']}: {result['message']}"
            metrics = result.get("metrics")
            if metrics:
                status += f" flip={metrics['flip']:.4f} ssim={metrics['ssim']:.4f} iou={metrics['iou']:.4f}"
            print(f"[{index}/{len(scenes)}] {key} {status}", flush=True)

    parity = check_parity(manifest, results)
    environment = {}
    for folder in references.values():
        if isinstance(folder, Path):
            meta = json.loads((folder / "meta.json").read_text(encoding="utf-8"))
            environment = {"browser": meta.get("browser", ""), "gpu": meta.get("gpu", "")}
            break
    report = {"platform": platform.platform(), "width": args.width, "height": args.height, "frames": args.frames,
              "driver": str(args.driver), "manifest_sha256": file_sha256(MANIFEST),
              "camera": manifest["camera"], "background": manifest["background"],
              "reference": {**manifest["reference"], **environment} if args.cache else None,
              "parity": parity, "results": results}
    with (args.output / "results.json").open("w", encoding="utf-8") as stream:
        json.dump(report, stream, indent=2)
        stream.write("\n")
    write_html(manifest, report, args.output)


def check_parity(manifest, results):
    """Checks that the silhouettes of the parity scenes overlay, which proves both renderers share the camera."""
    rule = manifest["parity"]
    checks = []
    for result in results:
        key = f"{result['scene']}/{result['variant']}"
        if key not in rule["scenes"]:
            continue
        iou = (result.get("metrics") or {}).get("iou")
        status = "unscored" if iou is None else ("ok" if iou >= rule["minimumIoU"] else "failed")
        checks.append({"scene": key, "iou": iou, "status": status})
        print(f"camera parity: {key} iou={iou} (minimum {rule['minimumIoU']}) {status}", flush=True)
    return checks


# --- Report -------------------------------------------------------------------------------------------------------


def write_html(manifest, report, output):
    rows = []
    for tier in manifest["tiers"]:
        tier_results = [r for r in report["results"] if r["tier"] == tier["name"]]
        if not tier_results:
            continue
        rows.append(f"<h2>{html.escape(tier['name'])}</h2><p>{html.escape(tier['description'])}</p>")
        for result in tier_results:
            images = "".join(f"<img src='{html.escape(name)}'>" for name in result.get("files", {}).values())
            if result["status"] == "ok":
                facts = (f"import {result['import_us'] / 1000:.1f} ms, first frame {result['first_frame_us'] / 1000:.1f} ms, "
                         f"frame {result['frame_median_us'] / 1000:.2f} ms median, {result['triangles']} triangles")
            else:
                facts = f"{html.escape(result['stage'])}: {html.escape(str(result['message']))}"
            metrics = result.get("metrics")
            scores = (f", FLIP {metrics['flip']:.4f}, SSIM {metrics['ssim']:.4f}, PSNR {metrics['psnr']:.2f} dB, "
                      f"silhouette IoU {metrics['iou']:.4f}" if metrics else "")
            rows.append(f"<div class='scene'><h3>{html.escape(result['scene'])} <small>{html.escape(result['variant'])}"
                        f"</small></h3><p>{facts}{scores}</p>"
                        f"<div class='pair'>{images}</div></div>")
    page = ("<!DOCTYPE html><html><head><meta charset='utf-8'><title>Prism render benchmark</title><style>"
            "body{font-family:sans-serif;background:#16171a;color:#ddd;margin:2em}"
            ".pair{display:grid;grid-template-columns:1fr 1fr;gap:8px}.pair img{width:100%}"
            "small{color:#888}</style></head><body><h1>Prism render benchmark</h1>"
            f"<p>{html.escape(report['platform'])}, {report['width']}x{report['height']}, {report['frames']} frames. "
            "Left: Prism. Right: the reference renderer, from the same camera.</p>" + "".join(rows) + "</body></html>")
    (output / "report.html").write_text(page, encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("prepare", "reference", "run"):
        command = commands.add_parser(name)
        command.add_argument("--corpus", type=Path, required=True, help="external directory holding the scenes")
        command.add_argument("--tier", action="append", help="select a tier; repeatable")
        command.add_argument("--scene", action="append", help="select a scene by name; repeatable")
    for name in ("reference", "run"):
        command = commands.choices[name]
        command.add_argument("--width", type=int, default=1280)
        command.add_argument("--height", type=int, default=720)
        command.add_argument("--timeout", type=int, default=600, help="seconds allowed per scene")
    commands.choices["reference"].add_argument("--cache", type=Path, required=True,
                                               help="external directory for the reference renderer and its images")
    run_parser = commands.choices["run"]
    run_parser.add_argument("--driver", type=Path, required=True, help="the prismbench executable")
    run_parser.add_argument("--output", type=Path, required=True, help="directory for images and reports")
    run_parser.add_argument("--cache", type=Path, help="reference cache; renders missing reference images and scores")
    run_parser.add_argument("--frames", type=int, default=30, help="steady frames measured after the first")
    args = parser.parse_args()
    manifest = load_manifest()
    if args.command == "prepare":
        prepare(args, manifest)
    elif args.command == "reference":
        args.cache.mkdir(parents=True, exist_ok=True)
        reference(args, manifest)
    else:
        run(args, manifest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
