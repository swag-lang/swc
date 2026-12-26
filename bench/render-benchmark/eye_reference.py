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


DISTANCE, SCENE_RADIUS, FOV = 0.058, 0.028, 31
YAW = {"front": 0, "oblique": 30}
SKY = (0.28, 0.30, 0.34)
LAMP_POSITION = (-0.028, 0.034, 0.044)
LAMP_RADIUS = 0.009
LAMP_RADIANCE = 24


def usd_scene(meshes, planar):
    lamp = f'''def SphereLight "Key" {{
    float inputs:radius = {LAMP_RADIUS}
    float inputs:intensity = {LAMP_RADIANCE}
    double3 xformOp:translate = {tuple_text(LAMP_POSITION)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
}}'''
    return '\n\n'.join(['#usda 1.0\n(metersPerUnit = 1\n upAxis = "Y")',
                        *eye_materials(planar=planar), *eye_prims(0, (0, 0, 0), meshes), lamp]) + '\n'


def rgb(color):
    return {"type": "rgb", "value": list(color)}


def reference_scene(mi, meshes):
    scene = {"type": "scene", "integrator": {"type": "path", "max_depth": 12},
             "sky": {"type": "constant", "radiance": rgb(SKY)},
             "lamp": {"type": "sphere", "center": LAMP_POSITION, "radius": LAMP_RADIUS,
                      "emitter": {"type": "area", "radiance": rgb((LAMP_RADIANCE,) * 3)}}}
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


def cornea_mask(yaw, size):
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
    return (square > 0) & (hit[:, :, 2] > IRIS_Z) & (np.linalg.norm(hit[:, :, :2], axis=-1) < 0.98 * LIMBUS_RADIUS)


def measure(args, folder):
    scores = {}
    for view, yaw in YAW.items():
        output = folder / f"{args.label}-{view}.pam"
        command = [str(args.driver), str(folder / f"eye-{args.mode}.usda"), str(output), str(args.size), str(args.size),
                   str(args.frames), "-target", "0", "0", "0", "-distance", str(DISTANCE), "-radius", str(SCENE_RADIUS),
                   "-yaw", str(yaw), "-pitch", "0", "-fov", str(FOV), "-sky", *map(str, SKY), "-samples", "1",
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
        mask = cornea_mask(yaw, args.size)
        write_png(output.with_suffix(".png"), actual)
        scores[view] = {"cornea_rgb_mae": float(np.abs(ref[mask] - actual[mask]).mean()),
                        "image_ssim": ssim(ref, actual), "profile": profile}
        print(view, f"cornea MAE {scores[view]['cornea_rgb_mae']:.5f}", f"SSIM {scores[view]['image_ssim']:.5f}", flush=True)
    (folder / f"{args.label}.json").write_text(json.dumps(scores, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--label", default="prism")
    parser.add_argument("--mode", choices=("planar", "fixed"), default="planar")
    parser.add_argument("--size", type=int, default=224)
    parser.add_argument("--spp", type=int, default=512)
    parser.add_argument("--frames", type=int, default=30)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()
    if min(args.size, args.spp, args.frames, args.threads) < 1:
        parser.error("size, samples, frames and threads must be positive")
    script = Path(__file__)
    revision = hashlib.sha256(script.read_bytes() + script.with_name("eyes.py").read_bytes()).hexdigest()[:10]
    folder = args.output.resolve() / f"{args.size}-{args.spp}spp-{revision}"
    folder.mkdir(parents=True, exist_ok=True)
    meshes = list(eye_meshes())
    (folder / "eye-planar.usda").write_text(usd_scene(meshes, True), encoding="ascii")
    (folder / "eye-fixed.usda").write_text(usd_scene(meshes, False), encoding="ascii")
    if any(not (folder / f"reference-{name}.png").exists() for name in YAW):
        import drjit as dr
        import mitsuba as mi

        if mi.__version__ != MITSUBA_VERSION:
            raise ValueError(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
        mi.set_variant("llvm_ad_rgb")
        dr.set_thread_count(args.threads)
        scene = reference_scene(mi, meshes)
        for view, yaw in YAW.items():
            radiance, _, _ = render_job(mi, scene, sensor(mi, camera(yaw), args.size, args.size), args.spp, 32, 29)
            write_png(folder / f"reference-{view}.png", display_image(radiance))
            print(f"reference {view} {args.spp} spp", flush=True)
    if args.driver:
        args.driver = args.driver.resolve()
        measure(args, folder)


if __name__ == "__main__":
    main()
