"""Compare the limbus and eyelid contacts of the MakeHuman fixture with Mitsuba."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess

import numpy as np

from benchimage import read_netpbm, read_png, write_png
from eyes import CORNEA_IOR, CORNEA_ROUGHNESS, LIMBUS_RADIUS, PUPIL_COLOR, SCLERA_COLOR
from gireference import render_job, sensor
from humanhead import (LASH_COLOR, SKIN_ALBEDO, SKIN_IOR, SKIN_ROUGHNESS,
                       TEAR_IOR, TEAR_ROUGHNESS, face_meshes, face_stage, load_head)
from organic import MITSUBA_VERSION, display_image, rgb


DISTANCE, SCENE_RADIUS, FOV = 0.076, 0.30, 30
YAW = {"front": 0, "oblique": 30}
SKY = (0.23, 0.25, 0.30)
LAMPS = (
    ((-0.032, 0.037, 0.043), 0.012, (24, 21, 17)),
    ((0.035, 0.013, 0.039), 0.010, (4.4, 5.2, 6.1)),
)
REGIONS = ("limbus", "upper_lid", "lower_lid")


def camera(target, yaw):
    angle = np.deg2rad(yaw)
    eye = target + DISTANCE * np.array((np.sin(angle), 0, np.cos(angle)))
    far = DISTANCE + 2 * SCENE_RADIUS
    return {"target": target, "eye": eye, "verticalFov": FOV,
            "near": max(DISTANCE - 2 * SCENE_RADIUS, far * 0.001), "far": far}


def dielectric(ior, roughness):
    return {"type": "roughdielectric", "int_ior": ior, "ext_ior": 1.0, "distribution": "ggx", "alpha": roughness**2}


def reference_scene(mi, meshes, lamps):
    scene = {"type": "scene", "integrator": {"type": "path", "max_depth": 14, "rr_depth": 7},
             "sky": {"type": "constant", "radiance": rgb(SKY)}}
    for number, (position, radius, power) in enumerate(lamps):
        scene[f"Lamp{number}"] = {"type": "sphere", "center": position.tolist(), "radius": radius,
                                  "emitter": {"type": "area", "radiance": rgb(power)}}
    for mesh in meshes:
        props = mi.Properties()
        if mesh.material == "Skin":
            bsdf = {"type": "roughplastic", "distribution": "ggx", "alpha": SKIN_ROUGHNESS**2,
                    "int_ior": SKIN_IOR, "ext_ior": 1.0, "diffuse_reflectance": rgb(SKIN_ALBEDO)}
        elif mesh.material == "Cornea":
            bsdf = dielectric(CORNEA_IOR, CORNEA_ROUGHNESS)
        elif mesh.material == "Tear":
            bsdf = dielectric(TEAR_IOR, TEAR_ROUGHNESS)
        else:
            color = {"Sclera": SCLERA_COLOR, "Pupil": PUPIL_COLOR, "Lash": LASH_COLOR}.get(mesh.material, SKIN_ALBEDO)
            reflectance = {"type": "mesh_attribute", "name": "vertex_color"} if mesh.colors is not None else rgb(color)
            bsdf = {"type": "diffuse", "reflectance": reflectance}
        props["bsdf"] = mi.load_dict(bsdf)
        shape = mi.Mesh(mesh.name, len(mesh.points), len(mesh.faces), props=props, has_vertex_normals=True)
        params = mi.traverse(shape)
        params["vertex_positions"] = mesh.points.ravel()
        params["vertex_normals"] = mesh.normals.ravel()
        params["faces"] = mesh.faces.ravel()
        params.update()
        if mesh.colors is not None:
            shape.add_attribute("vertex_color", 3, mesh.colors.ravel())
        scene[mesh.name] = shape
    return mi.load_dict(scene)


def close_to_lid(points, rail):
    """The visible surface falls within a millimeter of the inner lid margin."""
    distance2 = np.full(len(points), np.inf)
    for start, end in zip(rail[:-1], rail[1:]):
        direction = end - start
        delta = points - start
        u = np.clip(np.einsum("ij,j->i", delta, direction) / (direction @ direction), 0, 1)
        nearest = delta - u[:, None] * direction
        distance2 = np.minimum(distance2, np.einsum("ij,ij->i", nearest, nearest))
    return distance2 < 0.001**2


def reference_masks(mi, scene, view, width, height, center, contacts):
    forward = (view["target"] - view["eye"]) / DISTANCE
    right = np.cross(forward, (0, 1, 0))
    up = np.cross(right, forward)
    size = 2 * np.tan(np.deg2rad(FOV / 2)) / height
    x, y = np.meshgrid(np.arange(width) + 0.5 - width / 2, height / 2 - np.arange(height) - 0.5)
    direction = forward + (x[:, :, None] * right + y[:, :, None] * up) * size
    direction /= np.linalg.norm(direction, axis=-1, keepdims=True)
    rays = mi.Ray3f(mi.Point3f(*view["eye"].tolist()), mi.Vector3f(*direction.reshape(-1, 3).astype(np.float32).T))
    hits = scene.ray_intersect(rays)
    points = np.asarray(hits.p).T
    names = {shape.id(): shape for shape in scene.shapes()}
    cornea = np.asarray(hits.shape == mi.ShapePtr(names["Cornea0"]))
    radius = np.linalg.norm(points[:, :2] - center[:2], axis=-1) / LIMBUS_RADIUS
    limbus = cornea & (radius > 0.78) & (radius < 0.98)
    visible = np.asarray(hits.is_valid())
    upper, lower = (visible & close_to_lid(points, rail) for rail in contacts[:2])
    tear = np.asarray(hits.shape == mi.ShapePtr(names["Tear0"]))
    lashes = np.asarray(hits.shape == mi.ShapePtr(names["Lashes0"]))
    if not tear.any() or not lashes.any():
        raise RuntimeError("the near eye must show both the lashes and lower tear meniscus")
    return np.stack((limbus, upper, lower), axis=-1).reshape(height, width, 3), tear.reshape(height, width), int(lashes.sum())


def make_reference(args, folder, meshes, lamps, center, target, contacts):
    import drjit as dr
    import mitsuba as mi

    if mi.__version__ != MITSUBA_VERSION:
        raise ValueError(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
    mi.set_variant("llvm_ad_rgb")
    dr.set_thread_count(args.threads)
    scene = reference_scene(mi, meshes, lamps)
    for name, yaw in YAW.items():
        view = camera(target, yaw)
        masks, tear, lashes = reference_masks(mi, scene, view, args.width, args.height, center, contacts)
        if not masks.any(axis=(0, 1)).all():
            raise RuntimeError(f"a comparison region is hidden in the {name} view")
        write_png(folder / f"masks-{name}.png", masks.astype(float))
        write_png(folder / f"meniscus-{name}.png", tear.astype(float)[..., None])
        images = render_job(mi, scene, sensor(mi, view, args.width, args.height), args.spp, 32, 63)
        for part, image in zip(("", "-even", "-odd"), images):
            write_png(folder / f"reference-{name}{part}.png", display_image(image))
        coverage = dict(zip(REGIONS, map(int, masks.sum(axis=(0, 1)))))
        print(name, {**coverage, "meniscus": int(tear.sum()), "lashes": lashes}, flush=True)


def measure(args, folder, asset, target):
    results = {}
    for view, yaw in YAW.items():
        output = folder / f"{args.label}-{view}.pam"
        command = [str(args.driver.resolve()), str(asset), str(output), str(args.width), str(args.height), str(args.frames),
                   "-target", *map(str, target), "-distance", str(DISTANCE), "-radius", str(SCENE_RADIUS),
                   "-yaw", str(yaw), "-pitch", "0", "-fov", str(FOV), "-sky", *map(str, SKY), "-samples", str(args.samples),
                   "-shader-cache", str(folder / "shader-cache")]
        run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        output.with_suffix(".log").write_text(run.stdout, encoding="utf-8")
        run.check_returncode()
        profile = next((json.loads(line[8:]) for line in run.stdout.splitlines() if line.startswith("profile ")), None)
        if profile is None or any(line.startswith("error ") for line in run.stdout.splitlines()):
            raise RuntimeError(run.stdout)
        actual = read_netpbm(output)[:, :, :3]
        write_png(output.with_suffix(".png"), actual)
        reference, even, odd = (read_png(folder / f"reference-{view}{part}.png") for part in ("", "-even", "-odd"))
        masks = read_png(folder / f"masks-{view}.png") > 0.5
        tear = read_png(folder / f"meniscus-{view}.png")[:, :, 0] > 0.5
        error, noise = np.abs(actual - reference), np.abs(even - odd)
        scores = {name: {"pixels": int(region.sum()), "rgb_mae": float(error[region].mean()),
                         "reference_halves_mae": float(noise[region].mean())}
                  for name, region in zip((*REGIONS, "meniscus"), (*masks.transpose(2, 0, 1), tear))}
        results[view] = {"regions": scores, "profile": profile}
        print(view, scores, flush=True)
    (folder / f"{args.label}.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--mode", choices=("full", "bare", "planar"), default="full")
    parser.add_argument("--label", default="prism")
    parser.add_argument("--width", type=int, default=416)
    parser.add_argument("--height", type=int, default=320)
    parser.add_argument("--spp", type=int, default=768)
    parser.add_argument("--samples", type=int, choices=(1, 4), default=1)
    parser.add_argument("--frames", type=int, default=35)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()
    if min(args.width, args.height, args.spp) < 64 or min(args.threads, args.frames) < 1:
        parser.error("use at least 64 pixels, 64 samples and one worker and frame")
    if Path(args.label).name != args.label or args.label in ("", ".", ".."):
        parser.error("--label must be a plain file name")

    script = Path(__file__)
    revision = hashlib.sha256(b"".join(script.with_name(name).read_bytes() for name in (script.name, "humanhead.py", "eyes.py"))).hexdigest()[:10]
    folder = args.output.resolve() / f"{args.width}x{args.height}-{args.spp}spp-{revision}"
    folder.mkdir(parents=True, exist_ok=True)
    head, faces, eyes = load_head(args.source)
    center = eyes[0]
    target = center + (0, 0.0003, 0.012)
    lamps = [(target + position, radius, power) for position, radius, power in LAMPS]
    meshes, contacts = face_meshes(head, faces, eyes, trim=args.mode != "bare")
    asset = folder / f"face-{args.mode}.usda"
    asset.write_text(face_stage(meshes, lamps, separate=args.mode != "planar", scattering=False), encoding="ascii")
    print(asset, sum(len(mesh.faces) for mesh in meshes), "triangles", flush=True)
    reference_files = [f"reference-{view}{part}.png" for view in YAW for part in ("", "-even", "-odd")]
    reference_files += [f"{name}-{view}.png" for view in YAW for name in ("masks", "meniscus")]
    if not all((folder / name).exists() for name in reference_files):
        complete = face_meshes(head, faces, eyes)[0] if args.mode == "bare" else meshes
        make_reference(args, folder, complete, lamps, center, target, contacts)
    if args.driver:
        measure(args, folder, asset, target)


if __name__ == "__main__":
    main()
