"""Compare a planar iris behind a curved cornea with Mitsuba 3.7.1."""

import argparse
import hashlib
import json
import math
from pathlib import Path
import subprocess

import numpy as np

from benchimage import read_netpbm, read_png, ssim, write_png
from eyes import (CORNEA_CENTER, CORNEA_IOR, CORNEA_RADIUS, CORNEA_ROUGHNESS,
                  IRIS_Z, LIMBUS_RADIUS, PUPIL_COLOR, SCLERA_COLOR, eye_materials,
                  eye_meshes, eye_prims)
from gireference import render_job, sensor
from organic import MITSUBA_VERSION, display_image, tuple_text


DISTANCE, SCENE_RADIUS, FOV = 0.055, 0.026, 31
YAW = {"front": 0, "oblique": 30}
SKY = (0.28, 0.30, 0.34)
LAMPS = {
    "Key": ((-0.022, 0.029, 0.037), 0.0075, (27.0, 23.8, 20.5)),
    "Fill": ((0.039, 0.011, 0.024), 0.010, (4.6, 5.2, 6.3)),
}


def usd_scene(meshes, mode, strength):
    lamps = [f'''def SphereLight "{name}" {{
    float inputs:radius = {radius}
    float inputs:intensity = {max(power)}
    color3f inputs:color = {tuple_text(np.asarray(power) / max(power))}
    double3 xformOp:translate = {tuple_text(position)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
}}''' for name, (position, radius, power) in LAMPS.items()]
    return '\n\n'.join(['#usda 1.0\n(metersPerUnit = 1\n upAxis = "Y")',
                        *eye_materials(planar=mode != "fixed", detailed=True, caustic={"iris": 0, "caustic": strength}.get(mode)), *eye_prims(0, (0, 0, 0), meshes), *lamps]) + '\n'


def rgb(color):
    return {"type": "rgb", "value": list(color)}


def reference_scene(mi, meshes):
    scene = {"type": "scene", "integrator": {"type": "path", "max_depth": 12},
             "sky": {"type": "constant", "radiance": rgb(SKY)}}
    for name, (position, radius, power) in LAMPS.items():
        scene[name] = {"type": "sphere", "center": position, "radius": radius,
                       "emitter": {"type": "area", "radiance": rgb(power)}}
    materials = {"Sclera": {"type": "diffuse", "reflectance": rgb(SCLERA_COLOR)},
                 "Pupil": {"type": "diffuse", "reflectance": rgb(PUPIL_COLOR)},
                 "Iris": {"type": "diffuse", "reflectance": {"type": "mesh_attribute", "name": "vertex_color"}},
                 "Cornea": {"type": "roughdielectric", "distribution": "ggx", "alpha": CORNEA_ROUGHNESS**2,
                            "int_ior": CORNEA_IOR, "ext_ior": 1.0}}
    for name, (points, normals, triangles, colors) in meshes:
        props = mi.Properties()
        props["bsdf"] = mi.load_dict(materials[name])
        mesh = mi.Mesh(name, len(points), len(triangles), props=props, has_vertex_normals=True)
        params = mi.traverse(mesh)
        params["vertex_positions"] = points.ravel()
        params["vertex_normals"] = normals.ravel()
        params["faces"] = triangles.ravel()
        params.update()
        if len(colors):
            mesh.add_attribute("vertex_color", 3, colors.ravel())
        scene[name] = mesh
    return mi.load_dict(scene)


def camera(yaw):
    angle = math.radians(yaw)
    return {"eye": [DISTANCE * math.sin(angle), 0, DISTANCE * math.cos(angle)],
            "target": [0, 0, 0], "verticalFov": FOV,
            "near": DISTANCE - 2 * SCENE_RADIUS, "far": DISTANCE + 2 * SCENE_RADIUS}


def cornea_masks(yaw, size):
    cam = camera(yaw)
    at = np.asarray(cam["eye"])
    forward = -at / DISTANCE
    up = np.array((0, 1, 0))
    right = np.cross(forward, up)
    pixel = ((np.arange(size) + 0.5) * (2 / size) - 1) * math.tan(math.radians(FOV / 2))
    ray = forward + pixel[None, :, None] * right - pixel[:, None, None] * up
    ray /= np.linalg.norm(ray, axis=-1, keepdims=True)
    delta = at - (0, 0, CORNEA_CENTER)
    along = ray @ delta
    square = along**2 - (delta @ delta - CORNEA_RADIUS**2)
    hit = at + (-along - np.sqrt(np.maximum(square, 0)))[:, :, None] * ray
    radius = np.linalg.norm(hit[:, :, :2], axis=-1) / LIMBUS_RADIUS
    cornea = (square > 0) & (hit[:, :, 2] > IRIS_Z) & (radius < 0.98)
    return {"cornea": cornea, "limbus": cornea & (radius > 0.78)}


def measure(args, folder, asset):
    scores = {}
    for view, yaw in YAW.items():
        output = folder / f"{args.label}-{view}.pam"
        command = [str(args.driver), str(asset), str(output), str(args.size), str(args.size),
                   str(args.frames), "-target", "0", "0", "0", "-distance", str(DISTANCE), "-radius", str(SCENE_RADIUS),
                   "-yaw", str(yaw), "-pitch", "0", "-fov", str(FOV), "-sky", *map(str, SKY), "-samples", str(args.samples),
                   "-shader-cache", str(folder / "shader-cache")]
        run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (folder / f"{args.label}-{view}.log").write_text(run.stdout, encoding="utf-8")
        run.check_returncode()
        lines = run.stdout.splitlines()
        profile = next((json.loads(line[8:]) for line in lines if line.startswith("profile ")), None)
        if profile is None or any(line.startswith("error ") for line in lines):
            raise RuntimeError(run.stdout)
        ref = read_png(folder / f"reference-{view}.png")
        actual = read_netpbm(output)[:, :, :3]
        masks = cornea_masks(yaw, args.size)
        even, odd = (read_png(folder / f"reference-{view}-{part}.png") for part in ("even", "odd"))
        error = np.abs(ref - actual)
        noise = np.abs(even - odd)
        write_png(output.with_suffix(".png"), actual)
        scores[view] = {"image_ssim": ssim(ref, actual), "profile": profile}
        for name, mask in masks.items():
            scores[view][f"{name}_rgb_mae"] = float(error[mask].mean())
            scores[view][f"{name}_reference_halves_mae"] = float(noise[mask].mean())
        print(view, {key: value for key, value in scores[view].items() if key != "profile"}, flush=True)
    (folder / f"{args.label}.json").write_text(json.dumps(scores, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--label", default="prism")
    parser.add_argument("--mode", choices=("planar", "fixed", "iris", "caustic"), default="planar")
    parser.add_argument("--caustic-strength", type=float, default=0.25, help="Strength of the direct caustic in caustic mode")
    parser.add_argument("--size", type=int, default=224)
    parser.add_argument("--spp", type=int, default=512)
    parser.add_argument("--frames", type=int, default=30)
    parser.add_argument("--samples", type=int, choices=(1, 4), default=1)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()
    if min(args.size, args.frames, args.threads) < 1 or args.spp < 64:
        parser.error("size, frames and threads must be positive, and the reference needs at least 64 samples")
    if not 0 <= args.caustic_strength <= 1:
        parser.error("--caustic-strength must be between zero and one")
    if Path(args.label).name != args.label or args.label in ("", ".", ".."):
        parser.error("--label must be a plain file name")
    script = Path(__file__)
    revision = hashlib.sha256(script.read_bytes() + script.with_name("eyes.py").read_bytes()).hexdigest()[:10]
    folder = args.output.resolve() / f"{args.size}-{args.spp}spp-{revision}"
    folder.mkdir(parents=True, exist_ok=True)
    meshes = list(eye_meshes(detailed=True))
    suffix = f"-{args.caustic_strength}" if args.mode == "caustic" else ""
    asset = folder / f"eye-{args.mode}{suffix}.usda"
    asset.write_text(usd_scene(meshes, args.mode, args.caustic_strength), encoding="ascii")
    if not all((folder / f"reference-{name}{part}.png").exists()
               for name in YAW for part in ("", "-even", "-odd")):
        import drjit as dr
        import mitsuba as mi

        if mi.__version__ != MITSUBA_VERSION:
            raise ValueError(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
        mi.set_variant("llvm_ad_rgb")
        dr.set_thread_count(args.threads)
        scene = reference_scene(mi, meshes)
        for view, yaw in YAW.items():
            radiance, even, odd = render_job(mi, scene, sensor(mi, camera(yaw), args.size, args.size), args.spp, 32, 29)
            for part, image in (("", radiance), ("-even", even), ("-odd", odd)):
                write_png(folder / f"reference-{view}{part}.png", display_image(image))
            print(f"reference {view} {args.spp} spp", flush=True)
    if args.driver:
        args.driver = args.driver.resolve()
        measure(args, folder, asset)


if __name__ == "__main__":
    main()
