"""Fetch the pinned 3D scene corpus, render it with Prism and with a reference renderer, and compare them."""

import argparse
import base64
import hashlib
import html
import json
import math
from pathlib import Path
import os
import platform
import shutil
import statistics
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
METRICS = ("flip", "flip_covered", "ssim", "psnr", "iou")
TIMES = ("import_us", "first_frame_us", "frame_median_us")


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
    # Line ends normalized, so that a checkout with CRLF ends finds the same images.
    harness = [hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest() for path in REFERENCE_HARNESS]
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
        browser = ""
        for line in process.stdout:
            words = line.rstrip("\n").split(" ", 3)
            if words[0] == "browser":
                browser = " ".join(words[1:])
                continue
            if words[0] not in ("ok", "error") or len(words) < 3:
                continue
            job = jobs[int(words[1])]
            if words[0] == "error":
                outcome[job["key"]] = " ".join(words[2:])
                print(f"reference: {job['key']} failed: {outcome[job['key']]}", flush=True)
                continue
            # Stored at once, so that an interrupted run keeps every scene it finished.
            black = benchimage.read_netpbm(Path(plan["jobs"][job["id"]]["black"]))
            white = benchimage.read_netpbm(Path(plan["jobs"][job["id"]]["white"]))
            color, coverage = benchimage.coverage_from_mattes(black, white)
            job["folder"].mkdir(parents=True, exist_ok=True)
            benchimage.write_png(job["folder"] / "color.png", color)
            benchimage.write_png(job["folder"] / "coverage.png", coverage)
            meta = {"scene": job["key"], "camera": job["camera"], "browser": browser,
                    "gpu": words[3] if len(words) > 3 else "", "seconds": float(words[2]),
                    "engine": manifest["reference"]["engine"],
                    "packages": [f"{p['name']}@{p['version']}" for p in manifest["reference"]["packages"]]}
            (job["folder"] / "meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")
            print(f"reference: {job['key']} ok in {words[2]} s", flush=True)
        if process.wait() != 0:
            raise RuntimeError(f"the reference renderer exited with code {process.returncode}")
    for job in jobs:
        if isinstance(outcome[job["key"]], Path) and not (job["folder"] / "meta.json").exists():
            outcome[job["key"]] = "not rendered"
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


# The reference renderer's settings, translated to the options of prismbench. The Sample Viewer's
# `environmentRotation` turns the lookup direction by that angle about +Y, so the environment appears turned the
# other way; Prism's `environmentRotation` turns the environment itself, counter-clockwise seen from above. The same
# frame therefore takes the opposite angle: measured on MetalRoughSpheres and DamagedHelmet, the reference at 0 and
# 90 degrees matches Prism at 0 and -90 (FLIP 0.008 to 0.009), and every other quarter turn scores 0.027 or worse.
TONE_MAPPERS = {"KHR_PBR_NEUTRAL": "PbrNeutral", "ACES_HILL": "Aces", "NONE": "Clamp"}


def lighting_arguments(manifest, environment):
    """Returns the prismbench options that light a scene as the reference does, with `environment`, the panorama."""
    settings = manifest["reference"]["settings"]
    arguments = ["-exposure", repr(float(settings["exposure"])), "-tone-mapper", TONE_MAPPERS[settings["toneMap"]],
                 "-headlight", "0", "-shadows", "false",
                 "-animation", "FirstFrame" if settings["animation"] == "first-frame" else "Rest"]
    if settings["useIBL"] and environment is not None:
        arguments += ["-environment", str(environment), "-environment-intensity", repr(float(settings["iblIntensity"])),
                      "-environment-rotation", repr(-float(settings["environmentRotation"]))]
    return arguments


def camera_arguments(camera):
    return ["-target", *(repr(value) for value in camera["target"]), "-distance", repr(camera["distance"]),
            "-radius", repr(camera["radius"]), "-yaw", repr(camera["yaw"]), "-pitch", repr(camera["pitch"]),
            "-fov", repr(camera["verticalFov"])]


def prism_matte(frame):
    return frame.with_name(frame.stem + ".white" + frame.suffix)


def measure(args, scene, camera, frame, lighting):
    """Renders one scene with prismbench into `frame`, over black, and its matte over white beside it.

    Both renderers are scored from the same two frames: what shows of the clear color through a
    pixel, including through transmissive surfaces, is what it does not cover.
    """
    entry = args.corpus / scene_key(scene) / scene["entry"]
    command = [str(args.driver), str(entry), str(frame), str(args.width), str(args.height), str(args.frames),
               *camera_arguments(camera), "-background", "0", "0", "0", "1", "-matte", str(prism_matte(frame)),
               *lighting, *(args.prism_option or [])]
    environment = dict(os.environ)
    if args.validation:
        # The device runs under the Khronos validation layer and the driver stops when it reported anything.
        environment["SWAG_PRISM_VALIDATION"] = "1"
    try:
        process = subprocess.run(command, capture_output=True, text=True, timeout=args.timeout, env=environment)
    except subprocess.TimeoutExpired:
        return {"status": "error", "stage": "process", "message": f"timeout after {args.timeout} s"}
    lines = [line for line in process.stdout.splitlines() if line.startswith(("ok", "error"))]
    result = parse_result(lines[-1] if lines else "")
    profiles = [line[len("profile "):] for line in process.stdout.splitlines() if line.startswith("profile ")]
    if profiles and result["status"] == "ok":
        result["profile"] = json.loads(profiles[-1])
    if process.returncode != 0 and result["status"] == "ok":
        result = {"status": "error", "stage": "process", "message": f"exit code {process.returncode}"}
    if result["status"] == "error":
        # A panic prints its message on the standard output; validation messages come before it.
        details = [line for line in process.stdout.splitlines() if line.startswith(("message:", "vulkan validation:"))]
        if details and result["stage"] == "process":
            result["message"] += f" ({details[0]})"
        elif not result["message"]:
            result["message"] = (process.stderr.strip().splitlines() or [""])[-1]
    return result


def score(manifest, result, frame, reference_folder, output):
    """Computes the metrics of a Prism frame against its reference image and writes the report's images."""
    background = manifest["background"]
    stem = f"{result['scene']}.{result['variant']}"
    images = {}
    if frame is not None:
        color, prism_alpha = benchimage.coverage_from_mattes(benchimage.read_netpbm(frame)[:, :, :3],
                                                             benchimage.read_netpbm(prism_matte(frame))[:, :, :3])
        images["prism"] = benchimage.composite(color, prism_alpha, background)
    if reference_folder is not None:
        color = benchimage.read_png(reference_folder / "color.png")
        reference_alpha = benchimage.read_png(reference_folder / "coverage.png")[:, :, 0]
        images["reference"] = benchimage.composite(color, reference_alpha, background)
    if len(images) == 2:
        errors = benchimage.flip(images["reference"], images["prism"])
        images["flip"] = benchimage.heat_map(errors)
        # The mean over the whole frame counts the background both frames share; the mean over what
        # either renderer covers measures the scene alone.
        covered = (reference_alpha > 0.5 / 255) | (prism_alpha > 0.5 / 255)
        result["metrics"] = {"flip": round(float(errors.mean()), 5),
                             "flip_covered": round(float(errors[covered].mean()) if covered.any() else 0.0, 5),
                             "ssim": round(benchimage.ssim(images["reference"], images["prism"]), 5),
                             "psnr": round(benchimage.psnr(images["reference"], images["prism"]), 3),
                             "iou": round(benchimage.iou(reference_alpha, prism_alpha), 5)}
    (output / "thumbs").mkdir(exist_ok=True)
    for role, image in images.items():
        name = f"{stem}.png" if role == "prism" else f"{stem}.{role}.png"
        benchimage.write_png(output / name, image)
        benchimage.write_png(output / "thumbs" / name, benchimage.downscale(image, thumbnail_factor(image)))
        result.setdefault("files", {})[role] = name


def thumbnail_factor(image):
    return max(1, image.shape[1] // 320)


def run(args, manifest):
    scenes = selected_scenes(manifest, args)
    args.output.mkdir(parents=True, exist_ok=True)
    cameras = resolve_cameras(manifest, scenes, args.corpus)

    # The reference renders first: one heavy job at a time.
    references = {}
    if args.cache:
        args.cache.mkdir(parents=True, exist_ok=True)
        references = render_references(manifest, scenes, cameras, args)

    # Prism takes the reference's lighting, with the environment of the reference cache.
    panorama = None
    if args.cache and manifest["reference"]["settings"]["useIBL"]:
        panorama = prepare_reference(manifest, args.cache)[1]["environment"]
    lighting = lighting_arguments(manifest, panorama)

    results = []
    with tempfile.TemporaryDirectory(dir=args.output) as scratch:
        for index, scene in enumerate(scenes, 1):
            key = scene_key(scene)
            camera = cameras[key]
            frame = Path(scratch) / f"{scene_stem(scene)}.pam"
            started = time.monotonic()
            if isinstance(camera, dict):
                result = measure(args, scene, camera, frame, lighting)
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
              "prism": {"arguments": [panorama.name if panorama is not None and a == str(panorama) else a
                                      for a in lighting + (args.prism_option or [])],
                        "validation": args.validation},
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


def tier_summary(results):
    ok = [r for r in results if r["status"] == "ok"]
    scored = [r["metrics"] for r in results if r.get("metrics")]
    summary = {"scenes": len(results), "ok": len(ok), "failed": len(results) - len(ok), "scored": len(scored)}
    for metric in METRICS:
        summary[metric] = statistics.mean(m[metric] for m in scored) if scored else None
    for name in TIMES:
        values = [r[name] for r in ok if name in r]
        summary[name] = statistics.median(values) if values else None
    return summary


def format_value(value, digits):
    return "" if value is None else f"{value:.{digits}f}"


def format_cost(profile):
    """Summarizes the median frame cost of a scene: GPU time and its costliest passes, then the CPU."""
    if not profile:
        return ""
    def top(timings):
        ranked = sorted(timings.items(), key=lambda item: -item[1]["median"])[:3]
        return ", ".join(f"{html.escape(name)} {value['median']:.2f}" for name, value in ranked)
    gpu = (f"GPU {profile['gpu']['median']:.2f} ({top(profile['passes'])})" if profile["gpu_timed"]
           else "GPU not timed")
    frame_jobs = {name: value for name, value in profile["jobs"].items() if "/" not in name}
    return f"{gpu}<br>CPU {profile['cpu']['median']:.2f} ({top(frame_jobs)})"


def write_html(manifest, report, output):
    scenes = {scene_key(scene): scene for scene in manifest["scenes"]}
    sections = []
    summary_rows = []
    for tier in manifest["tiers"]:
        tier_results = [r for r in report["results"] if r["tier"] == tier["name"]]
        if not tier_results:
            continue
        summary = tier_summary(tier_results)
        summary_rows.append(
            f"<tr><td><a href='#{tier['name']}'>{html.escape(tier['name'])}</a></td><td>{summary['scenes']}</td>"
            f"<td>{summary['ok']}</td><td>{summary['failed']}</td><td>{summary['scored']}</td>"
            + "".join(f"<td>{format_value(summary[m], 4 if m != 'psnr' else 2)}</td>" for m in METRICS)
            + "".join(f"<td>{format_value(summary[t] / 1000 if summary[t] is not None else None, 2)}</td>" for t in TIMES)
            + "</tr>")
        rows = []
        for result in tier_results:
            scene = scenes[f"{result['scene']}/{result['variant']}"]
            metrics = result.get("metrics") or {}
            images = result.get("files", {})
            cells = []
            for role in ("prism", "reference", "flip"):
                name = images.get(role)
                cells.append(f"<td><a href='{html.escape(name)}'><img src='thumbs/{html.escape(name)}'></a></td>" if name
                             else "<td><div class='none'>none</div></td>")
            if result["status"] == "ok":
                failure = ""
            else:
                failure = f"{html.escape(result['stage'])}: {html.escape(str(result['message']))}"
            if result.get("reference") not in (None, "ok"):
                failure += f"{'<br>' if failure else ''}reference: {html.escape(str(result['reference']))}"
            extensions = ", ".join(scene["extensionsRequired"]) or ""
            used = ", ".join(e for e in scene["extensionsUsed"] if e not in scene["extensionsRequired"])
            rows.append(
                f"<tr><td><b>{html.escape(result['scene'])}</b><br><small>{html.escape(result['variant'])}</small></td>"
                + "".join(cells)
                + "".join(f"<td data-v='{metrics[m] if m in metrics else ''}'>"
                          f"{format_value(metrics.get(m), 4 if m != 'psnr' else 2)}</td>" for m in METRICS)
                + "".join(f"<td data-v='{result.get(t, '')}'>"
                          f"{format_value(result[t] / 1000 if t in result else None, 2)}</td>" for t in TIMES)
                + f"<td data-v='{result.get('triangles', '')}'>{result.get('triangles', '')}</td>"
                + f"<td class='why'><small>{format_cost(result.get('profile'))}</small></td>"
                + f"<td class='why'>{failure + '<br>' if failure else ''}<small>requires: {html.escape(extensions) or 'core'}"
                + (f"; uses: {html.escape(used)}" if used else "") + "</small></td></tr>")
        header = ("<tr><th>Scene</th><th>Prism</th><th>Reference</th><th>FLIP map</th>"
                  "<th class='sort'>FLIP</th><th class='sort'>Covered FLIP</th><th class='sort'>SSIM</th><th class='sort'>PSNR</th><th class='sort'>IoU</th>"
                  "<th class='sort'>Import ms</th><th class='sort'>First frame ms</th><th class='sort'>Median frame ms</th>"
                  "<th class='sort'>Triangles</th><th>Frame cost ms</th><th>Failure and extensions</th></tr>")
        sections.append(f"<h2 id='{tier['name']}'>{html.escape(tier['name'])}</h2><p>{html.escape(tier['description'])} "
                        f"Mean FLIP {format_value(summary['flip'], 4)}, mean SSIM {format_value(summary['ssim'], 4)}, "
                        f"{summary['failed']} of {summary['scenes']} failed.</p>"
                        f"<table class='scenes'><thead>{header}</thead><tbody>{''.join(rows)}</tbody></table>")
    reference = report.get("reference")
    if reference:
        packages = ", ".join(f"{p['name']} {p['version']}" for p in reference["packages"])
        environment = next(f for f in reference["files"] if f["role"] == "environment")
        settings = ", ".join(f"{key} {json.dumps(value)}" for key, value in reference["settings"].items())
        reference_text = (f"Reference: {html.escape(reference['engine'])} ({html.escape(packages)}) in "
                          f"{html.escape(reference.get('browser', ''))} on {html.escape(reference.get('gpu', ''))}, "
                          f"environment {html.escape(environment['name'])}, {html.escape(settings)}.")
    else:
        reference_text = "No reference renderer: run with --cache to score the frames."
    camera = report["camera"]
    page = ("<!DOCTYPE html><html><head><meta charset='utf-8'><title>Prism render benchmark</title><style>"
            "body{font-family:sans-serif;background:#16171a;color:#ddd;margin:2em}a{color:#9bd}"
            "table{border-collapse:collapse}td,th{border-bottom:1px solid #333;padding:4px 6px;text-align:right;"
            "vertical-align:middle}th{background:#222;position:sticky;top:0}th.sort{cursor:pointer}"
            "th.sort:hover{color:#fff}td:first-child,td.why{text-align:left}td.why{max-width:24em;font-size:90%}"
            ".scenes img{width:200px;display:block}.none{width:200px;height:60px;border:1px dashed #555;display:flex;"
            "align-items:center;justify-content:center;color:#777}small{color:#888}</style></head><body>"
            "<h1>Prism render benchmark</h1>"
            f"<p>{html.escape(report['platform'])}, {report['width']}x{report['height']}, {report['frames']} frames. "
            f"Camera: fit to the scene bounds, yaw {camera['yaw']}, pitch {camera['pitch']}, vertical field of view "
            f"{camera['verticalFov']} degrees, unless the scene overrides it. Both images are composited over "
            f"{report['background']}. FLIP is the mean LDR FLIP error (lower is better); SSIM is on luma; IoU compares "
            "the silhouettes. Times are medians over the scenes that rendered.</p>"
            f"<p>{reference_text}</p><p>Camera parity, silhouette IoU of at least {manifest['parity']['minimumIoU']}: "
            + (", ".join(f"{html.escape(c['scene'])} {html.escape(c['status'])} ({c['iou']})" for c in report["parity"])
               or "not measured") + ".</p>"
            "<table><thead><tr><th>Tier</th><th>Scenes</th><th>Rendered</th><th>Failed</th><th>Scored</th>"
            "<th>FLIP</th><th>Covered FLIP</th><th>SSIM</th><th>PSNR</th><th>IoU</th><th>Import ms</th><th>First frame ms</th>"
            "<th>Median frame ms</th></tr></thead><tbody>" + "".join(summary_rows) + "</tbody></table>"
            + "".join(sections) +
            "<script>for (const th of document.querySelectorAll('th.sort')) th.addEventListener('click', () => {"
            "const table = th.closest('table'), body = table.tBodies[0], column = th.cellIndex;"
            "const up = th.dataset.up !== '1'; th.dataset.up = up ? '1' : '0';"
            "const value = (row) => { const v = row.cells[column].dataset.v; return v === '' ? NaN : Number(v); };"
            "const rows = [...body.rows].sort((a, b) => { const x = value(a), y = value(b);"
            "if (isNaN(x)) return isNaN(y) ? 0 : 1; if (isNaN(y)) return -1; return up ? x - y : y - x; });"
            "for (const row of rows) body.appendChild(row); });</script></body></html>")
    (output / "report.html").write_text(page, encoding="utf-8")


# --- Compare ------------------------------------------------------------------------------------------------------


def compare(args):
    """Prints the scenes whose quality or time regressed from `old` to `new`; exits with 1 when any did."""
    old, new = (json.loads(path.read_text(encoding="utf-8")) for path in (args.old, args.new))
    before = {(r["scene"], r["variant"]): r for r in old["results"]}
    regressions, improvements, compared = [], [], 0
    for result in new["results"]:
        previous = before.get((result["scene"], result["variant"]))
        if previous is None:
            continue
        compared += 1
        name = f"{result['scene']}/{result['variant']}"
        if previous["status"] == "ok" and result["status"] != "ok":
            regressions.append(f"{name}: now fails at {result['stage']}: {result['message']}")
            continue
        if previous["status"] != "ok" and result["status"] == "ok":
            improvements.append(f"{name}: now renders")
        old_metrics, new_metrics = previous.get("metrics") or {}, result.get("metrics") or {}
        # Higher is better for every metric but FLIP.
        limits = {"flip": -args.flip, "flip_covered": -args.flip_covered, "ssim": args.ssim, "psnr": args.psnr,
                  "iou": args.iou}
        for metric, limit in limits.items():
            if metric not in old_metrics or metric not in new_metrics:
                continue
            delta = new_metrics[metric] - old_metrics[metric]
            digits = 2 if metric == "psnr" else 4
            change = f"{name}: {metric} {old_metrics[metric]:.{digits}f} -> {new_metrics[metric]:.{digits}f}"
            if (limit > 0 and delta < -limit) or (limit < 0 and delta > -limit):
                regressions.append(change)
            elif (limit > 0 and delta > limit) or (limit < 0 and delta < limit):
                improvements.append(change)
        for time_name in TIMES:
            if result["status"] != "ok" or time_name not in previous or time_name not in result:
                continue
            was, now = previous[time_name] / 1000, result[time_name] / 1000
            if now - was > max(args.time * was, args.time_floor):
                regressions.append(f"{name}: {time_name[:-3]} {was:.2f} ms -> {now:.2f} ms")
            elif was - now > max(args.time * was, args.time_floor):
                improvements.append(f"{name}: {time_name[:-3]} {was:.2f} ms -> {now:.2f} ms")
    for line in regressions:
        print(f"regressed {line}")
    if args.improvements:
        for line in improvements:
            print(f"improved {line}")
    print(f"compared {compared} scenes: {len(regressions)} regressions, {len(improvements)} improvements")
    if old.get("platform") != new.get("platform") or old.get("width") != new.get("width"):
        print("note: the two results come from different platforms or image sizes; times are not comparable")
    if old.get("prism") != new.get("prism"):
        print("note: Prism ran with different settings or validation in the two results")
    return 1 if regressions else 0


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
    run_parser.add_argument("--validation", action="store_true",
                            help="run Prism under the Khronos validation layer; a scene fails on any message")
    run_parser.add_argument("--prism-option", action="append",
                            help="extra prismbench argument after the lighting options, such as -shadows; repeatable")
    compare_parser = commands.add_parser("compare", help="print the scenes that regressed between two results.json")
    compare_parser.add_argument("old", type=Path)
    compare_parser.add_argument("new", type=Path)
    compare_parser.add_argument("--flip", type=float, default=0.01, help="largest accepted rise of the FLIP mean")
    compare_parser.add_argument("--flip-covered", type=float, default=0.02,
                                help="largest accepted rise of the FLIP mean over the covered pixels")
    compare_parser.add_argument("--ssim", type=float, default=0.01, help="largest accepted fall of SSIM")
    compare_parser.add_argument("--psnr", type=float, default=0.5, help="largest accepted fall of PSNR, in dB")
    compare_parser.add_argument("--iou", type=float, default=0.005, help="largest accepted fall of the silhouette IoU")
    compare_parser.add_argument("--time", type=float, default=0.15, help="largest accepted relative rise of a time")
    compare_parser.add_argument("--time-floor", type=float, default=1.0,
                                help="time changes below this many milliseconds are ignored")
    compare_parser.add_argument("--improvements", action="store_true", help="also print the scenes that improved")
    args = parser.parse_args()
    if args.command == "compare":
        return compare(args)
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
