"""Measure lateral skin transport across a cast shadow in Prism and Mitsuba."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess

import numpy as np

from benchimage import read_netpbm, read_pfm, srgb_to_linear, write_pfm, write_png
from gireference import render_job, sensor
from organic import MITSUBA_VERSION, display_image, rgb, tuple_text, usd_material


RADIUS = 0.075
LENGTHS = (0.017, 0.0065, 0.0031)
SKIN_COLOR = (0.71, 0.39, 0.23)
ROUGHNESS, IOR = 0.46, 1.4
DISTANCE, SCENE_RADIUS, FOV = 0.39, 0.21, 34
LAMP, LAMP_RADIUS = (0.14, 0.25, 0.27), 0.032
BLOCKER, BLOCKER_RADIUS = (0.077, 0.125, 0.17), 0.025
RADIANCE = (92.0, 80.0, 64.0)


def usd_scene(blocked):
    skin = usd_material("Skin", SKIN_COLOR, ROUGHNESS, IOR, f'''float inputs:specular_weight = 0.62
        float inputs:subsurface_weight = 1
        float inputs:subsurface_radius = {LENGTHS[0]}
        color3f inputs:subsurface_radius_scale = {tuple_text(np.asarray(LENGTHS) / LENGTHS[0])}
        color3f inputs:subsurface_color = {tuple_text(SKIN_COLOR)}''')
    objects = ['#usda 1.0\n(\n    metersPerUnit = 1\n    upAxis = "Y"\n)', skin]
    spheres = [("Receiver", "Skin", (0, 0, 0), RADIUS)]
    if blocked:
        objects.append(usd_material("Dark", (0.025, 0.025, 0.025), 0.75))
        spheres.append(("Blocker", "Dark", BLOCKER, BLOCKER_RADIUS))
    for name, material, center, radius in spheres:
        objects.append(f'''def Sphere "{name}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    double radius = {radius}
    double3 xformOp:translate = {tuple_text(center)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
    rel material:binding = </{material}>
}}''')
    objects.append(f'''def SphereLight "Key" {{
    float inputs:radius = {LAMP_RADIUS}
    float inputs:intensity = {max(RADIANCE)}
    color3f inputs:color = {tuple_text(np.asarray(RADIANCE) / max(RADIANCE))}
    double3 xformOp:translate = {tuple_text(LAMP)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
}}''')
    return '\n\n'.join(objects) + '\n'


def reference(mi, blocked):
    diffuse = np.asarray(SKIN_COLOR)
    albedo = 1 - np.exp(-5.09406 * diffuse + 2.61188 * diffuse**2 - 4.31805 * diffuse**3)
    extinction = 1 / (np.asarray(LENGTHS) * np.sqrt(3 * (1 - albedo)))
    scene = {"type": "scene", "integrator": {"type": "volpathmis", "max_depth": 32, "rr_depth": 6},
             "skin": {"type": "sphere", "radius": RADIUS,
                      "bsdf": {"type": "roughdielectric", "int_ior": IOR, "ext_ior": 1.0,
                               "distribution": "ggx", "alpha": ROUGHNESS**2},
                      "interior": {"type": "homogeneous", "albedo": rgb(albedo),
                                   "sigma_t": rgb(extinction / extinction.max()), "scale": float(extinction.max())}},
             "key": {"type": "sphere", "center": LAMP, "radius": LAMP_RADIUS,
                     "emitter": {"type": "area", "radiance": rgb(RADIANCE)}}}
    if blocked:
        scene["blocker"] = {"type": "sphere", "center": BLOCKER, "radius": BLOCKER_RADIUS,
                            "bsdf": {"type": "diffuse", "reflectance": rgb((0.025,) * 3)}}
    return mi.load_dict(scene)


def make_reference(args, folder):
    import drjit as dr
    import mitsuba as mi

    if mi.__version__ != MITSUBA_VERSION:
        raise ValueError(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
    mi.set_variant("llvm_ad_rgb")
    dr.set_thread_count(args.threads)
    far = DISTANCE + 2 * SCENE_RADIUS
    camera = {"eye": (0, 0, DISTANCE), "target": (0, 0, 0), "verticalFov": FOV,
              "near": max(DISTANCE - 2 * SCENE_RADIUS, far * 0.001), "far": far}
    view = sensor(mi, camera, args.size, args.size)
    for blocked, name in ((False, "open"), (True, "blocked")):
        image, even, odd = render_job(mi, reference(mi, blocked), view, args.spp, 16, 49)
        for part, radiance in (("", image), ("-even", even), ("-odd", odd)):
            write_pfm(folder / f"reference-{name}{part}.pfm", radiance)
        write_png(folder / f"reference-{name}.png", display_image(image))
        print(f"reference {name}", flush=True)


def center_mask(size):
    pixel = ((np.arange(size) + 0.5) * (2 / size) - 1) * np.tan(np.deg2rad(FOV / 2))
    x, y = np.meshgrid(pixel, -pixel)
    direction = np.stack((x, y, -np.ones_like(x)), axis=-1)
    direction /= np.linalg.norm(direction, axis=-1, keepdims=True)
    camera = np.array((0, 0, DISTANCE))

    def hit_distance(center, radius):
        delta = camera - center
        along = direction @ delta
        discr = along**2 - (delta @ delta - radius**2)
        return np.where(discr >= 0, -along - np.sqrt(np.maximum(discr, 0)), np.inf)

    receiver = hit_distance(np.zeros(3), RADIUS * 0.94)
    shield = hit_distance(np.asarray(BLOCKER), BLOCKER_RADIUS * 1.22)
    return np.isfinite(receiver) & (receiver < shield)


def ratio(open_image, blocked):
    # Filter radiance before division. Two binomial passes suppress isolated path outliers
    # without letting the black background turn into a skin sample.
    def smooth(image):
        for _ in range(2):
            for axis in (0, 1):
                before = np.take(image, np.maximum(np.arange(image.shape[axis]) - 1, 0), axis=axis)
                after = np.take(image, np.minimum(np.arange(image.shape[axis]) + 1, image.shape[axis] - 1), axis=axis)
                image = (before + 2 * image + after) * 0.25
        return image

    return np.clip(smooth(blocked) / np.maximum(smooth(open_image), 1e-4), 0, 1.2)


def measure(args, folder):
    images, timings = {}, {}
    for view in ("open", "blocked"):
        output = folder / f"{args.label}-{view}.pam"
        command = [str(args.driver.resolve()), str(folder / f"{view}.usda"), str(output), str(args.size), str(args.size),
                   str(args.frames), "-target", "0", "0", "0", "-distance", str(DISTANCE), "-radius", str(SCENE_RADIUS),
                   "-yaw", "0", "-pitch", "0", "-fov", str(FOV), "-sky", "0", "0", "0", "-samples", "1",
                   "-stops", "0", "-shader-cache", str(folder / "shader-cache")]
        run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=True)
        (folder / f"{args.label}-{view}.log").write_text(run.stdout, encoding="utf-8")
        profile = next((json.loads(line[8:]) for line in run.stdout.splitlines() if line.startswith("profile ")), None)
        if profile is None or any(line.startswith("error ") for line in run.stdout.splitlines()):
            raise RuntimeError(run.stdout)
        images[view] = srgb_to_linear(read_netpbm(Path(str(output) + ".full.0.pam"))[:, :, :3])
        timings[view] = profile
        write_png(output.with_suffix(".png"), read_netpbm(output)[:, :, :3])
    ref_open, ref_blocked = (read_pfm(folder / f"reference-{view}.pfm") for view in ("open", "blocked"))
    target = ratio(ref_open, ref_blocked)
    actual = ratio(images["open"], images["blocked"])
    mean = target.mean(axis=-1)
    mask = center_mask(args.size) & (ref_open.min(axis=-1) > 0.025) & (mean > 0.1) & (mean < 0.9)
    if not mask.any():
        raise RuntimeError("reference has no usable skin penumbra")
    write_png(folder / "penumbra.png", mask[..., None].astype(float))
    write_png(folder / f"{args.label}-shadow-ratio.png", np.where(mask[..., None], actual, 0))
    write_png(folder / "reference-shadow-ratio.png", np.where(mask[..., None], target, 0))
    noise = [ratio(*(read_pfm(folder / f"reference-{view}-{part}.pfm") for view in ("open", "blocked")))
             for part in ("even", "odd")]
    results = {"penumbra_pixels": int(mask.sum()), "ratio_mae_rgb": np.abs(target[mask] - actual[mask]).mean(axis=0).tolist(),
               "reference_halves_mae_rgb": np.abs(noise[0][mask] - noise[1][mask]).mean(axis=0).tolist(),
               "profile": timings}
    (folder / f"{args.label}.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    print({name: value for name, value in results.items() if name != "profile"})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--label", default="prism")
    parser.add_argument("--size", type=int, default=224)
    parser.add_argument("--spp", type=int, default=512)
    parser.add_argument("--threads", type=int, default=2)
    parser.add_argument("--frames", type=int, default=30)
    args = parser.parse_args()
    if args.size < 64 or args.spp < 32 or min(args.threads, args.frames) < 1:
        parser.error("use at least 64 pixels, 32 reference samples and one worker and frame")
    if Path(args.label).name != args.label or args.label in ("", ".", ".."):
        parser.error("--label must be a plain file name")
    revision = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()[:10]
    folder = args.output.resolve() / f"{args.size}-{args.spp}spp-{revision}"
    folder.mkdir(parents=True, exist_ok=True)
    for blocked, name in ((False, "open"), (True, "blocked")):
        (folder / f"{name}.usda").write_text(usd_scene(blocked), encoding="ascii")
    if not all((folder / f"reference-{name}{part}.pfm").exists()
               for name in ("open", "blocked") for part in ("", "-even", "-odd")):
        make_reference(args, folder)
    if args.driver:
        measure(args, folder)
    print(folder)


if __name__ == "__main__":
    main()
