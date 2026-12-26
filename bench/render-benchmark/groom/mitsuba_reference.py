"""Path trace a pose extracted by reference_input.py in Mitsuba."""

import argparse
import json
from pathlib import Path
import tempfile
import sys

import drjit as dr
import mitsuba as mi
import numpy as np

from capture import CAMERAS

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from benchimage import tone_map, write_png, write_pfm
from eyes import revolved, spherical_profile
from face_reference import dielectric
from gireference import render_job, sensor
from organic import MITSUBA_VERSION, rgb


def camera(style):
    target, distance = CAMERAS[style]
    yaw, pitch = np.deg2rad([23, 5])
    eye = target + distance * np.array(
        [np.sin(yaw) * np.cos(pitch), np.sin(pitch), np.cos(yaw) * np.cos(pitch)]
    )
    return {"eye": eye.tolist(), "target": target, "verticalFov": 38, "near": 0.025, "far": 3}


def mesh_of(obj, arrays):
    name = obj["name"]
    inputs = obj["inputs"]
    roughness = inputs.get("roughness", 0.45)
    color = inputs.get("diffuseColor", (0.18, 0.18, 0.18))
    has_color = obj.get("color", False)
    reflectance = {"type": "mesh_attribute", "name": "vertex_color"} if has_color else rgb(color)
    if inputs.get("transmission_weight", 0) > 0.5:
        bsdf = dielectric(inputs.get("ior", 1.45), roughness)
    elif has_color:
        bsdf = {"type": "diffuse", "reflectance": reflectance}
    else:
        bsdf = {
            "type": "roughplastic",
            "int_ior": inputs.get("ior", 1.45),
            "diffuse_reflectance": reflectance,
            "distribution": "ggx",
            "alpha": roughness**2,
        }
    props = mi.Properties()
    props["bsdf"] = mi.load_dict(bsdf)
    points = arrays[f"{name}.points"]
    indices = arrays[f"{name}.faceVertexIndices"]
    transform = np.asarray(obj["matrix"])
    mesh = mi.Mesh(name, len(points), len(indices) // 3, props=props, has_vertex_normals=True)
    params = mi.traverse(mesh)
    params["vertex_positions"] = (points @ transform[:3, :3] + transform[3, :3]).ravel()
    params["vertex_normals"] = arrays[f"{name}.normals"].ravel()
    params["faces"] = indices.ravel()
    params.update()
    if has_color:
        mesh.add_attribute("vertex_color", 3, arrays[f"{name}.color"].ravel())
    return mesh


def groom(obj, arrays, folder):
    name = obj["name"]
    ends = np.cumsum(arrays[f"{name}.curveVertexCounts"])[:-1]
    points = np.column_stack((arrays[f"{name}.points"], 0.5 * arrays[f"{name}.widths"]))
    paths = np.split(points, ends)
    colors = arrays[f"{name}.color"]
    luminance = colors @ [0.2126, 0.7152, 0.0722]
    roughness = obj["inputs"]["roughness"]
    # Match the interpretation of Cycles' Color mode: RGB is the apparent
    # reflectance of a groom, from which the fiber absorption is estimated.
    fit = 5.969 + roughness * (
        -0.215 + roughness * (2.532 + roughness * (-10.73 + roughness * (5.574 + 0.245 * roughness)))
    )
    # The hair plugin takes constant absorption. Share it among similarly colored strands.
    for index, group in enumerate(np.array_split(np.argsort(luminance), 8)):
        filename = folder / f"{index}.txt"
        filename.write_text(
            "\n\n".join("\n".join(" ".join(f"{value:.8f}" for value in p) for p in paths[n]) for n in group)
            + "\n",
            encoding="ascii",
        )
        color = colors[group].mean(axis=0)
        yield f"{name}{index}", {
            "type": "linearcurve",
            "filename": str(filename),
            "bsdf": {
                "type": "hair",
                "int_ior": 1.5,
                "ext_ior": 1.0,
                "scale_tilt": 2.2,
                "longitudinal_roughness": roughness,
                "azimuthal_roughness": roughness,
                "sigma_a": rgb((np.log(np.clip(color, 1e-5, 1)) / fit) ** 2),
            },
        }


def lamps(center, radius, radiance):
    # Approximate the apparent disc with point emitters. Like Prism's scene
    # lights, they illuminate the groom without occluding its camera.
    toward = center / np.linalg.norm(center)
    right = np.cross(toward, [0, 1, 0])
    right /= np.linalg.norm(right)
    up = np.cross(right, toward)
    count = 24
    power = rgb(radiance * np.pi * radius**2 / count)
    for i in range(count):
        angle = i * 2.39996323
        spread = radius * np.sqrt((i + 0.5) / count)
        at = center + spread * (np.cos(angle) * right + np.sin(angle) * up)
        yield {"type": "point", "position": at.tolist(), "intensity": power}


def scene_of(arrays, folder):
    scene = {
        "type": "scene",
        "integrator": {"type": "path", "max_depth": 16, "rr_depth": 7},
        "sky": {"type": "constant", "radiance": rgb(0.55 * np.array([0.13, 0.17, 0.23]))},
    }
    for obj in json.loads(str(arrays["objects"])):
        name, kind = obj["name"], obj["kind"]
        transform = np.asarray(obj["matrix"])
        if kind == "SphereLight":
            lights = lamps(transform[3, :3], obj["radius"], obj["intensity"] * np.asarray(obj["color"]))
            scene.update((f"{name}_{i}", light) for i, light in enumerate(lights))
        elif kind == "Sphere":
            points, normals, faces, _ = revolved(spherical_profile(1, 0, np.linspace(0, np.pi, 33)))
            normals = normals @ np.linalg.inv(transform[:3, :3]).T
            normals /= np.linalg.norm(normals, axis=1, keepdims=True)
            data = {
                f"{name}.points": points,
                f"{name}.normals": normals,
                f"{name}.faceVertexIndices": faces.ravel(),
            }
            scene[name] = mesh_of(obj, data)
        elif kind == "Mesh":
            scene[name] = mesh_of(obj, arrays)
        else:
            scene.update(groom(obj, arrays, folder))
    return mi.load_dict(scene)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pose", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--style", required=True, choices=CAMERAS)
    parser.add_argument("--size", type=int, default=512)
    parser.add_argument("--samples", type=int, default=256)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()
    if mi.__version__ != MITSUBA_VERSION:
        parser.error(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
    mi.set_variant("llvm_ad_rgb")
    dr.set_thread_count(args.threads)
    with tempfile.TemporaryDirectory() as folder, np.load(args.pose) as arrays:
        scene = scene_of(arrays, Path(folder))
        view = sensor(mi, camera(args.style), args.size, args.size)
        image, even, odd = render_job(mi, scene, view, args.samples, 16, 29)
    for label, pixels in (("", image), ("-even", even), ("-odd", odd)):
        exposed = 0.75 * pixels
        write_png(args.output.with_name(args.output.stem + label + ".png"), tone_map(exposed))
        if not label:
            write_pfm(args.output.with_suffix(".pfm"), exposed)


if __name__ == "__main__":
    main()
