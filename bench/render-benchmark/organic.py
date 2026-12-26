"""Compare Prism's skin and fiber materials to a volumetric and hair path-traced reference."""

import argparse
import hashlib
import json
import math
import random
import subprocess
from pathlib import Path

import numpy as np

from benchimage import linear_to_srgb, pbr_neutral, read_netpbm, read_png, ssim, write_pfm, write_png
from gireference import render_job, sensor


MITSUBA_VERSION = "3.7.1"
DISTANCE, PITCH, FOV = 5.2, 8, 31
SKIN_ALBEDO = (0.63, 0.32, 0.19)
SKIN_LENGTH = (0.17, 0.056, 0.022)
SKIN_IOR, SKIN_ROUGHNESS = 1.4, 0.42
SKY = (0.18, 0.23, 0.32)
LIGHTS = {"front": (2.4, 3.8, 2.1), "rim": (-3.6, 3.8, -3.3)}
LIGHT_RADIUS = 0.95
LIGHT_RADIANCE = (24, 22, 20)
GROOMS = (
    ("hair", 0.0, 360, 6, 0.0065, (0.29, 0.14, 0.055), 0.33, 3.0, (0.055, 0.025, 0.014)),
    ("fur", 1.65, 1100, 4, 0.007, (0.62, 0.39, 0.19), 0.57, 1.5, (0.25, 0.14, 0.055)),
)


def tuple_text(values):
    return "(" + ", ".join(f"{value:.7f}" for value in values) + ")"


def usd_material(name, color, roughness, ior=1.5, body="", custom=""):
    return f'''def Material "{name}" {{
    {custom}
    token outputs:surface.connect = </{name}/P.outputs:out>
    def Shader "P" {{
        uniform token info:id = "ND_open_pbr_surface_surfaceshader"
        color3f inputs:base_color = {tuple_text(color)}
        float inputs:specular_roughness = {roughness}
        float inputs:specular_ior = {ior}
        {body}
    }}
}}'''


def usd_sphere(name, center, material, radius):
    return f'''def Sphere "{name}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    double radius = {radius}
    double3 xformOp:translate = ({center}, 0, 0)
    uniform token[] xformOpOrder = ["xformOp:translate"]
    rel material:binding = </{material}>
}}'''


def groom_points(count, steps, center, is_hair):
    generator = random.Random(2026)
    for index in range(count):
        azimuth = index * 2.39996323
        height = 0.02 + 0.98 * index / count if is_hair else 2 * index / count - 1
        radius = math.sqrt(1 - height * height)
        strand = []
        length = generator.uniform(0.35, 0.74) if is_hair else generator.uniform(0.07, 0.18)
        for step in range(steps):
            t = step / (steps - 1)
            phi = azimuth + (0.32 if is_hair else 0.06) * t
            radial = 0.60 + length * (0.30 if is_hair else 0.85) * t
            strand.append((center + math.cos(phi) * radius * radial,
                           height * radial - length * (1 if is_hair else 0.15) * t * t,
                           math.sin(phi) * radius * radial))
        # Both readers evaluate the same uniform cubic B-spline, including the end points.
        yield [strand[0], strand[0], *strand, strand[-1], strand[-1]]


def input_files(folder):
    skin = f"""float inputs:subsurface_weight = 1
        float inputs:subsurface_radius = {SKIN_LENGTH[0]}
        color3f inputs:subsurface_radius_scale = {tuple_text(np.array(SKIN_LENGTH) / SKIN_LENGTH[0])}
        color3f inputs:subsurface_color = {tuple_text(SKIN_ALBEDO)}"""
    parts = ['#usda 1.0\n(\n    metersPerUnit = 1\n    upAxis = "Y"\n)',
             usd_material("Skin", SKIN_ALBEDO, SKIN_ROUGHNESS, SKIN_IOR, skin),
             usd_sphere("SkinStudy", -1.62, "Skin", 0.65)]
    for name, center, count, steps, radius, color, roughness, tilt, base in GROOMS:
        strands = list(groom_points(count, steps, center, name == "hair"))
        (folder / f"{name}.txt").write_text("\n\n".join(
            "\n".join(" ".join(f"{v:.7f}" for v in (*p, radius)) for p in strand) for strand in strands
        ) + "\n", encoding="ascii")
        parts += [
            usd_material(f"{name}Surface", color, roughness, custom=f"custom float prism:fiberCuticleTilt = {tilt}"),
            usd_material(f"{name}Root", base, 0.8), usd_sphere(f"{name}Base", center, f"{name}Root", 0.60),
            f'''def BasisCurves "{name}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token type = "cubic"
    uniform token basis = "bspline"
    int[] curveVertexCounts = [{", ".join(str(len(s)) for s in strands)}]
    point3f[] points = [{", ".join(tuple_text(p) for s in strands for p in s)}]
    float[] widths = [{radius * 2}] (interpolation = "constant")
    rel material:binding = </{name}Surface>
}}''',
        ]
    for rig, position in LIGHTS.items():
        light = f'''def SphereLight "Key" {{
    float inputs:radius = {LIGHT_RADIUS}
    float inputs:intensity = {max(LIGHT_RADIANCE)}
    color3f inputs:color = {tuple_text(np.array(LIGHT_RADIANCE) / max(LIGHT_RADIANCE))}
    double3 xformOp:translate = {tuple_text(position)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
}}'''
        path = folder / f"{rig}.usda"
        path.write_text("\n\n".join([*parts, light]) + "\n", encoding="ascii")


def rgb(values):
    return {"type": "rgb", "value": list(values)}


def reference_scene(folder, position):
    # Remap the diffuse albedo to single-scattering albedo (Chiang et al. 2016, skin
    # and cloth random walk). The inverse diffusion length is sqrt(3 * sigma_a * sigma_t).
    a = np.array(SKIN_ALBEDO)
    albedo = 1 - np.exp(-5.09406 * a + 2.61188 * a**2 - 4.31805 * a**3)
    extinction = 1 / (np.array(SKIN_LENGTH) * np.sqrt(3 * (1 - albedo)))
    scene = {
        "type": "scene",
        "integrator": {"type": "volpathmis", "max_depth": 64, "rr_depth": 8},
        "skin": {
            "type": "sphere", "center": [-1.62, 0, 0], "radius": 0.65,
            "bsdf": {"type": "roughdielectric", "distribution": "ggx", "alpha": SKIN_ROUGHNESS**2,
                     "int_ior": SKIN_IOR, "ext_ior": 1.0},
            "interior": {"type": "homogeneous", "albedo": rgb(albedo),
                         "sigma_t": rgb(extinction / extinction.max()), "scale": float(extinction.max())},
        },
    }
    for name, center, _, _, _, color, roughness, tilt, base in GROOMS:
        scene[name] = {
            "type": "bsplinecurve", "filename": str(folder / f"{name}.txt"),
            "bsdf": {"type": "hair", "int_ior": 1.5, "ext_ior": 1.0, "scale_tilt": tilt,
                     "longitudinal_roughness": roughness, "azimuthal_roughness": roughness,
                     "sigma_a": rgb(-0.5 * np.log(color))},
        }
        scene[f"{name}_base"] = {
            "type": "sphere", "center": [center, 0, 0], "radius": 0.60,
            "bsdf": {"type": "roughplastic", "distribution": "ggx", "alpha": 0.8**2,
                     "diffuse_reflectance": rgb(base), "int_ior": 1.5, "ext_ior": 1.0},
        }
    # A finite emitter lets volume paths that exit through the refractive boundary
    # hit the lamp. The same sphere luminance and radius are authored in USD.
    scene["light"] = {"type": "sphere", "center": list(position), "radius": LIGHT_RADIUS,
                      "emitter": {"type": "area", "radiance": rgb(LIGHT_RADIANCE)}}
    scene["sky"] = {"type": "constant", "radiance": rgb(SKY)}
    return scene


def camera():
    pitch = math.radians(PITCH)
    return {"target": [0, 0, 0], "eye": [0, DISTANCE * math.sin(pitch), DISTANCE * math.cos(pitch)],
            "verticalFov": FOV, "near": 0.1, "far": 30}


def display_image(linear):
    return linear_to_srgb(pbr_neutral(linear))


def make_reference(args, folder):
    import drjit as dr
    import mitsuba as mi

    if mi.__version__ != MITSUBA_VERSION:
        raise ValueError(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
    mi.set_variant("llvm_ad_rgb")
    dr.set_thread_count(args.threads)
    camera_sensor = sensor(mi, camera(), args.width, args.height)
    for name, position in LIGHTS.items():
        scene = mi.load_dict(reference_scene(folder, position))
        radiance, even, odd = render_job(mi, scene, camera_sensor, args.spp, 16, 29)
        write_pfm(folder / f"{name}.pfm", radiance)
        write_png(folder / f"{name}.png", display_image(radiance))
        write_png(folder / f"{name}.even.png", display_image(even))
        write_png(folder / f"{name}.odd.png", display_image(odd))
        print(f"reference {name} {args.spp} spp", flush=True)


def score(reference, actual):
    background = display_image(np.array(SKY))
    result = {}
    for name, limits in zip(("skin", "hair", "fur"), ((0.09, 0.35), (0.35, 0.64), (0.64, 0.92))):
        left, right = (round(reference.shape[1] * limit) for limit in limits)
        a, b = reference[:, left:right], actual[:, left:right]
        ma = (np.abs(a - background).max(axis=-1) > 0.035)
        mb = (np.abs(b - background).max(axis=-1) > 0.035)
        both, either = ma & mb, ma | mb
        if not both.any():
            raise ValueError(f"no common {name} foreground")
        result[name] = {
            "mae": float(np.abs(a[both] - b[both]).mean()),
            "bias": float((b[both] - a[both]).mean()),
            "foreground_iou": float(both.sum() / either.sum()),
            "ssim": ssim(a, b),
        }
    return result


def compare(args, folder):
    result = {}
    for name in LIGHTS:
        label = f"{args.label}-{name}"
        output = folder / f"{label}.pam"
        cmd = [str(args.driver), str(folder / f"{name}.usda"), str(output), str(args.width), str(args.height), str(args.frames),
               "-target", "0", "0", "0", "-distance", str(DISTANCE), "-radius", "2.4",
               "-yaw", "0", "-pitch", str(PITCH), "-fov", str(FOV), "-sky", *map(str, SKY), "-samples", "1",
               "-shader-cache", str(folder / "shader-cache")]
        run = subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (folder / f"{label}.log").write_text(run.stdout, encoding="utf-8")
        profile = next((json.loads(line[8:]) for line in run.stdout.splitlines() if line.startswith("profile ")), None)
        if profile is None or any(line.startswith("error ") for line in run.stdout.splitlines()):
            raise RuntimeError(run.stdout)
        actual = read_netpbm(output)[:, :, :3]
        write_png(folder / f"{label}.png", actual)
        result[name] = {
            "scores": score(read_png(folder / f"{name}.png"), actual),
            "noise": score(read_png(folder / f"{name}.even.png"), read_png(folder / f"{name}.odd.png")),
            "profile": profile,
        }
        print(json.dumps({name: result[name]["scores"]}), flush=True)
    (folder / f"{args.label}.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--label", default="prism")
    parser.add_argument("--width", type=int, default=480)
    parser.add_argument("--height", type=int, default=225)
    parser.add_argument("--spp", type=int, default=512)
    parser.add_argument("--frames", type=int, default=150)
    parser.add_argument("--threads", type=int, default=4)
    args = parser.parse_args()
    if args.driver:
        args.driver = args.driver.resolve()
    if args.width < 144 or args.height < 48 or args.spp < 32 or args.threads < 1:
        parser.error("use at least 144 by 48 pixels, 32 reference samples and one worker")
    if Path(args.label).name != args.label or args.label in ("", ".", ".."):
        parser.error("--label must be a plain file name")

    script_hash = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()[:12]
    folder = args.output.resolve() / f"{args.width}x{args.height}-{args.spp}spp-{script_hash}"
    folder.mkdir(parents=True, exist_ok=True)
    input_files(folder)
    if not all((folder / f"{name}{part}.png").exists() for name in LIGHTS for part in ("", ".even", ".odd")):
        make_reference(args, folder)
    if args.driver:
        compare(args, folder)
    print(folder)


if __name__ == "__main__":
    main()
