"""Generate a small skin fixture from the MakeHuman neutral face mesh."""

import argparse
import hashlib
from pathlib import Path

import numpy as np

from eyes import eye_materials, eye_meshes, eye_prims
from gireference import vertex_normals
from organic import SKIN_ALBEDO, SKIN_IOR, SKIN_ROUGHNESS, tuple_text, usd_material


BASE_SHA256 = "8e761e6624b8f54536409135d1636da63b32486a90d4897f84e121d144f6fb4c"
ATTRIBUTION = """# MakeHuman base mesh, CC0 1.0.
# Copyright (C) 2020 Data Collection AB. Cropped head with authored skin and eyes.
# https://github.com/makehumancommunity/makehuman/blob/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data/3dobjs/base.obj
"""


def load_head(source):
    raw = source.read_bytes()
    if hashlib.sha256(raw).hexdigest() != BASE_SHA256:
        raise ValueError(f"{source} is not the pinned MakeHuman base.obj")

    positions, body = [], []
    eyes = {"joint-l-eye": set(), "joint-r-eye": set()}
    group = ""
    for line in raw.decode("utf-8").splitlines():
        if line.startswith("v "):
            positions.append([float(value) for value in line[2:].split()])
        elif line.startswith("g "):
            group = line[2:].strip()
        elif line.startswith("f ") and (group == "body" or group in eyes):
            face = [int(value.split("/")[0]) - 1 for value in line[2:].split()]
            if group == "body":
                body.extend((face[0], face[i], face[i + 1]) for i in range(1, len(face) - 1))
            else:
                eyes[group].update(face)

    points = np.asarray(positions)
    triangles = np.asarray(body)
    triangles = triangles[(points[triangles, 1] > 6.25).all(axis=1)]
    used, remapped = np.unique(triangles, return_inverse=True)
    head = points[used]
    center = (head.min(axis=0) + head.max(axis=0)) / 2
    head = (head - center) * 0.1
    eyes = [(points[sorted(ids)].mean(axis=0) - center) * 0.1 for ids in eyes.values()]
    return head, remapped.reshape(-1, 3), eyes


def write_head(output, head, faces, eyes):
    normals = vertex_normals(head, faces)
    skin = """float inputs:subsurface_weight = 0.85
        float inputs:subsurface_radius = 0.004
        color3f inputs:subsurface_radius_scale = (1, 0.375, 0.175)
        color3f inputs:subsurface_color = (0.63, 0.32, 0.19)"""
    parts = ['#usda 1.0\n' + ATTRIBUTION + '(\n    metersPerUnit = 1\n    upAxis = "Y"\n)',
             usd_material("Skin", SKIN_ALBEDO, SKIN_ROUGHNESS, SKIN_IOR, skin),
             *eye_materials(),
             f'''def Mesh "Head" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token subdivisionScheme = "none"
    int[] faceVertexCounts = [{", ".join(["3"] * len(faces))}]
    int[] faceVertexIndices = [{", ".join(map(str, faces.ravel()))}]
    point3f[] points = [{", ".join(map(tuple_text, head))}]
    normal3f[] normals = [{", ".join(map(tuple_text, normals))}] (interpolation = "vertex")
    rel material:binding = </Skin>
}}''']
    meshes = list(eye_meshes())
    for number, center in enumerate(eyes):
        parts.extend(eye_prims(number, center, meshes))
    output.write_text("\n\n".join(parts) + "\n", encoding="ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    write_head(args.output, *load_head(args.source))
    print(args.output)


if __name__ == "__main__":
    main()
