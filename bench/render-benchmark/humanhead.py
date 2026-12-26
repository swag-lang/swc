"""Generate the MakeHuman face with layered eyes, lashes and lower tear menisci."""

import argparse
from dataclasses import dataclass
import hashlib
from pathlib import Path

import numpy as np

from eyes import CORNEA_CENTER, CORNEA_RADIUS, GLOBE_RADIUS, IRIS_Z, LIMBUS_RADIUS, eye_materials, eye_meshes
from gireference import vertex_normals
from organic import SKIN_ALBEDO, SKIN_IOR, SKIN_ROUGHNESS, tuple_text, usd_material


BASE_SHA256 = "8e761e6624b8f54536409135d1636da63b32486a90d4897f84e121d144f6fb4c"
ATTRIBUTION = """# MakeHuman base mesh, CC0 1.0.
# Copyright (C) 2020 Data Collection AB. Cropped head with authored skin and eyes.
# https://github.com/makehumancommunity/makehuman/blob/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data/3dobjs/base.obj
"""

TEAR_IOR = 1.336
TEAR_ROUGHNESS = 0.065
LASH_COLOR = (0.055, 0.028, 0.020)
SKIN_SCATTER = (0.004, 0.0015, 0.0007)
SKIN_TINT = (0.63, 0.32, 0.19)

# Remapped indices of the inner and outer margins in the pinned, cropped mesh.
# The opposing eyelids are their mirror about the sagittal plane.
LID_RAILS = (
    ((3029, 3028, 3032, 3027, 3026, 3025, 3008, 3007, 3009, 3010, 3011, 3012, 3013, 3014, 3015),
     (3003, 3002, 3006, 3001, 3000, 2999, 2982, 2981, 2983, 2984, 2985, 2986, 2987, 2988, 2989)),
    ((3030, 3031, 3024, 3023, 3022, 3021, 3020, 3019, 3018, 3017, 3016, 3015),
     (3004, 3005, 2998, 2997, 2996, 2995, 2994, 2993, 2992, 2991, 2990, 2989)),
)


@dataclass
class FaceMesh:
    name: str
    material: str
    points: np.ndarray
    faces: np.ndarray
    normals: np.ndarray
    colors: np.ndarray | None = None
    pivot: np.ndarray | None = None


def load_head(source, neck=False):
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
    cropped = triangles[(points[triangles, 1] > 6.25).all(axis=1)]
    used, remapped = np.unique(cropped, return_inverse=True)
    head = points[used]
    center = (head.min(axis=0) + head.max(axis=0)) / 2
    if neck:
        triangles = triangles[(points[triangles, 1] > 5.93).all(axis=1)]
        # Keep the original head vertices first so the authored eyelid indices still apply.
        used = np.r_[used, np.setdiff1d(triangles, used)]
        indices = np.empty(len(points), dtype=int)
        indices[used] = np.arange(len(used))
        remapped = indices[triangles]
        head = points[used]

    head = (head - center) * 0.1
    eyes = [(points[sorted(ids)].mean(axis=0) - center) * 0.1 for ids in eyes.values()]
    return head, remapped.reshape(-1, 3), eyes


def lid_rails(head, side):
    rails = [(head[list(inner)], head[list(outer)]) for inner, outer in LID_RAILS]
    if side > 0:
        return rails
    mirror = np.array((-1, 1, 1))
    return [tuple(head[np.argmin(np.sum((head[None, :, :] - (line * mirror)[:, None, :])**2, axis=-1), axis=1)]
                  for line in rail) for rail in rails]


def sample_rail(inner, outer, positions):
    distance = np.r_[0, np.cumsum(np.linalg.norm(np.diff(inner, axis=0), axis=1))]
    return tuple(np.column_stack([np.interp(positions * distance[-1], distance, axis) for axis in line.T])
                 for line in (inner, outer))


def strip_faces(rows, columns):
    starts = np.arange(rows * columns).reshape(rows, columns)[:-1, :-1].ravel()
    return np.concatenate((np.column_stack((starts, starts + columns, starts + 1)),
                           np.column_stack((starts + 1, starts + columns, starts + columns + 1))))


def tear_mesh(number, center, inner, outer):
    u = np.linspace(0.055, 0.89, 39)
    rim, cheek = (line - center for line in sample_rail(inner, outer, u))
    across = np.linspace(0, 1, 5)[None, :]
    taper = np.sin(np.linspace(0, np.pi, len(u)))**0.6
    taper = (0.06 + 0.94 * taper)[:, None]
    x = np.broadcast_to(rim[:, :1], (len(u), across.shape[1]))
    y = rim[:, 1:2] + taper * (across - 0.22) * 0.00085
    radial = x*x + y*y
    globe = np.sqrt(np.maximum(GLOBE_RADIUS**2 - radial, 0))
    cornea = CORNEA_CENTER + np.sqrt(np.maximum(CORNEA_RADIUS**2 - radial, 0))
    surface = np.where(radial < LIMBUS_RADIUS**2, cornea, globe)
    # The meniscus lies between the lid tread and the globe. Its face bows
    # back slightly before meeting the wet globe, giving a narrow highlight.
    lid = rim[:, 2:3] + 0.16 * (cheek[:, 2:3] - rim[:, 2:3])
    z = (1 - across) * lid + across * (surface + 0.000055) - taper * across * (1 - across) * 0.00075
    z = np.maximum(z, surface + 0.000035)
    points = np.stack((x, y, z), axis=-1).reshape(-1, 3) + center
    faces = strip_faces(*x.shape)
    if x[-1, 0] < x[0, 0]:
        faces = faces[:, ::-1]
    return FaceMesh(f"Tear{number}", "Tear", points, faces, vertex_normals(points, faces))


def lash_mesh(number, side, rails):
    points, faces = [], []
    t = np.linspace(0, 1, 7)[:, None]
    angle = np.arange(5) * (2 * np.pi / 5)
    rng = np.random.default_rng(42 + number)
    indices = np.arange(len(t) * len(angle)).reshape(len(t), -1)
    near, far = indices[:-1], indices[1:]
    right, tip = np.roll(near, -1, axis=1), np.roll(far, -1, axis=1)
    tube_faces = np.concatenate((np.stack((near, right, far), axis=-1).reshape(-1, 3),
                                np.stack((right, tip, far), axis=-1).reshape(-1, 3)))
    for lid, (inner, outer) in enumerate(rails):
        count = 29 if lid == 0 else 15
        u = np.linspace(0.09, 0.89, count) + rng.uniform(-0.006, 0.006, count)
        near, far = sample_rail(inner, outer, u)
        roots = 0.68 * near + 0.32 * far + (0, 0, -0.000035)
        for root, along in zip(roots, u):
            length = (0.0030 + 0.0016 * np.sin(np.pi * along)) if lid == 0 else 0.00145 + 0.0007 * along
            length *= rng.uniform(0.84, 1.16)
            vertical = (0.39 * t*t - 0.23 * t) if lid == 0 else -0.51 * t*t
            path = root + length * np.hstack((side * (along - 0.33) * 0.65 * t, vertical, t * (1 - 0.12*t)))
            axis = np.gradient(path, axis=0)
            axis /= np.linalg.norm(axis, axis=1, keepdims=True)
            east = np.cross((1, 0, 0), axis)
            east /= np.linalg.norm(east, axis=1, keepdims=True)
            north = np.cross(axis, east)
            radius = (0.000052 if lid == 0 else 0.000040) * rng.uniform(0.78, 1.25) * (0.026 + 0.974*(1-t)**0.78)
            ring = (np.cos(angle)[None, :, None] * east[:, None] + np.sin(angle)[None, :, None] * north[:, None])
            faces.append(tube_faces + len(points) * indices.size)
            points.append((path[:, None] + radius[:, None] * ring).reshape(-1, 3))
    vertices, triangles = np.concatenate(points), np.concatenate(faces)
    return FaceMesh(f"Lashes{number}", "Lash", vertices, triangles, vertex_normals(vertices, triangles))


def face_meshes(head, faces, eyes, trim=True):
    meshes = [FaceMesh("Head", "Skin", head, faces, vertex_normals(head, faces))]
    contacts = []
    eyeball = list(eye_meshes(detailed=True))
    for number, center in enumerate(eyes):
        for name, (points, normals, triangles, colors) in eyeball:
            meshes.append(FaceMesh(f"{name}{number}", name, points + center, triangles, normals,
                                   colors if len(colors) else None, center + (0, 0, IRIS_Z)))
        side = 1 if center[0] > 0 else -1
        rails = lid_rails(head, side)
        contacts.extend(line[0] for line in rails)
        if trim:
            meshes.extend((lash_mesh(number, side, rails), tear_mesh(number, center, *rails[1])))
    return meshes, contacts


def mesh_usd(mesh):
    painted = ('\n    color3f[] primvars:displayColor = [' + ", ".join(map(tuple_text, mesh.colors))
               + '] (interpolation = "vertex")') if mesh.colors is not None else ""
    points = mesh.points
    transform = ""
    if mesh.pivot is not None:
        points = points - mesh.pivot
        transform = f'''\n    double3 xformOp:translate = {tuple_text(mesh.pivot)}
    uniform token[] xformOpOrder = ["xformOp:translate"]'''
    return f'''def Mesh "{mesh.name}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token subdivisionScheme = "none"
    int[] faceVertexCounts = [{", ".join(["3"] * len(mesh.faces))}]
    int[] faceVertexIndices = [{", ".join(map(str, mesh.faces.ravel()))}]
    point3f[] points = [{", ".join(map(tuple_text, points))}]
    normal3f[] normals = [{", ".join(map(tuple_text, mesh.normals))}] (interpolation = "vertex"){painted}{transform}
    rel material:binding = </{mesh.material}>
}}'''


def face_stage(meshes, lamps=(), separate=True, scattering=True):
    skin = f'''float inputs:subsurface_weight = 0.85
        float inputs:subsurface_radius = {SKIN_SCATTER[0]}
        color3f inputs:subsurface_radius_scale = {tuple_text(np.asarray(SKIN_SCATTER) / SKIN_SCATTER[0])}
        color3f inputs:subsurface_color = {tuple_text(SKIN_TINT)}''' if scattering else ""
    parts = ['#usda 1.0\n' + ATTRIBUTION + '(\n    metersPerUnit = 1\n    upAxis = "Y"\n)',
             usd_material("Skin", SKIN_ALBEDO, SKIN_ROUGHNESS, SKIN_IOR, skin),
             *eye_materials(detailed=True, caustic=0 if separate else None),
             usd_material("Lash", LASH_COLOR, 0.72, body="float inputs:specular_weight = 0"),
             usd_material("Tear", (1, 1, 1), TEAR_ROUGHNESS, TEAR_IOR, body="float inputs:transmission_weight = 1",
                          custom="custom float prism:thickness = 0.00023")]
    parts.extend(mesh_usd(mesh) for mesh in meshes)
    for number, (position, radius, power) in enumerate(lamps):
        parts.append(f'''def SphereLight "Lamp{number}" {{
    float inputs:radius = {radius}
    float inputs:intensity = {max(power)}
    color3f inputs:color = {tuple_text(np.asarray(power) / max(power))}
    double3 xformOp:translate = {tuple_text(position)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
}}''')
    return "\n\n".join(parts) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    meshes, _ = face_meshes(*load_head(args.source))
    args.output.write_text(face_stage(meshes), encoding="ascii")
    print(args.output)


if __name__ == "__main__":
    main()
