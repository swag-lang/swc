"""Build and compare an original stylized woodland portrait in Prism and Mitsuba."""

import argparse
from dataclasses import dataclass, replace
import json
import math
from pathlib import Path
import subprocess

import numpy as np
from skimage.measure import marching_cubes

from benchimage import read_netpbm, read_png, ssim, write_png
from eyes import CORNEA_IOR, CORNEA_ROUGHNESS, IRIS_Z, PUPIL_COLOR, SCLERA_COLOR, eye_materials, eye_meshes
from gireference import render_job, sensor, vertex_normals
from organic import MITSUBA_VERSION, display_image, rgb, tuple_text, usd_material


TARGET = (0.089, 0.009, 0.008)
DISTANCE, SCENE_RADIUS, FOV = 0.67, 0.68, 34
YAW, PITCH = -13, 4
SKY = (0.27, 0.31, 0.37)
LAMPS = (
    ((0.44, 0.43, 0.32), 0.15, (32, 19, 9.5)),
    ((0.40, 0.44, -0.31), 0.105, (42, 24, 10)),
    ((-0.39, 0.12, 0.27), 0.17, (3.4, 4.9, 7.1)),
)
SKIN = (0.75, 0.402, 0.236)
SKIN_COMPANION = (0.72, 0.390, 0.265)
SCATTER = (0.016, 0.0061, 0.0030)
LOOKS = {
    "Skin": (SKIN, 0.46),
    "CompanionSkin": (SKIN_COMPANION, 0.49),
    "Lip": ((0.31, 0.094, 0.061), 0.52),
    "Hair": ((0.31, 0.153, 0.056), 0.57),
    "Brow": ((0.091, 0.038, 0.015), 0.57),
    "Fiber": ((0.38, 0.181, 0.053), 0.54),
    "SilverFiber": ((0.59, 0.32, 0.120), 0.61),
    "BrowFiber": ((0.12, 0.061, 0.020), 0.59),
    "CompanionHair": ((0.20, 0.061, 0.029), 0.56),
    "CompanionFiber": ((0.32, 0.104, 0.042), 0.59),
    "Cap": ((0.047, 0.071, 0.113), 0.59),
    "Band": ((0.073, 0.108, 0.157), 0.64),
    "Coat": ((0.095, 0.150, 0.133), 0.72),
    "Scarf": ((0.46, 0.164, 0.055), 0.67),
    "ScarfEdge": ((0.57, 0.261, 0.083), 0.64),
    "Brass": ((0.74, 0.39, 0.10), 0.30),
    "CompanionCap": ((0.15, 0.21, 0.14), 0.69),
    "CompanionBand": ((0.19, 0.25, 0.17), 0.66),
    "CompanionCoat": ((0.21, 0.095, 0.096), 0.70),
    "CompanionScarf": ((0.094, 0.17, 0.22), 0.69),
    "CompanionFold": ((0.11, 0.21, 0.25), 0.63),
}


@dataclass
class Mesh:
    name: str
    material: str
    points: np.ndarray
    faces: np.ndarray
    normals: np.ndarray
    colors: np.ndarray | None = None
    transform: np.ndarray | None = None


def ellipsoid(p, center, size, angle=0):
    x, y, z = (axis - offset for axis, offset in zip(p, center))
    if angle:
        c, s = math.cos(angle), math.sin(angle)
        x, y = x * c + y * s, -x * s + y * c
    rx, ry, rz = size
    return (np.sqrt((x / rx)**2 + (y / ry)**2 + (z / rz)**2) - 1) * min(size)


def soften(a, b, amount):
    overlap = np.maximum(amount - np.abs(a - b), 0) / amount
    return np.minimum(a, b) - overlap**2 * (amount / 4)


def joined(p, parts):
    center, size, angle, _ = parts[0]
    result = ellipsoid(p, center, size, angle)
    for center, size, angle, smooth in parts[1:]:
        result = soften(result, ellipsoid(p, center, size, angle), smooth)
    return result


def sculpt(name, material, field, low, high, spacing):
    grid = np.ogrid[tuple(slice(a, b + spacing, spacing) for a, b in zip(low, high))]
    vertices, triangles, _, _ = marching_cubes(field(grid), 0, spacing=(spacing,) * 3, allow_degenerate=False)
    points = vertices + low
    probes = np.eye(3) * spacing * 0.25
    gradient = np.column_stack([field((points + probe).T) - field((points - probe).T) for probe in probes])
    normals = gradient / np.maximum(np.linalg.norm(gradient, axis=1, keepdims=True), 1e-8)
    a, b, c = points[triangles].transpose(1, 0, 2)
    if np.einsum('ij,ij->', np.cross(b - a, c - a), normals[triangles].mean(axis=1)) < 0:
        triangles = triangles[:, ::-1]
    return Mesh(name, material, points, triangles, normals)


def face(p):
    parts = [((0, 0.035, -0.008), (0.091, 0.109, 0.079), -0.04, 0),
             ((0.004, -0.038, 0.025), (0.081, 0.070, 0.062), 0.02, 0.019),
             ((0.005, -0.075, 0.044), (0.058, 0.039, 0.050), 0, 0.016),
             ((0, -0.117, 0.005), (0.050, 0.079, 0.044), -0.12, 0.026),
             ((0.002, 0.045, 0.065), (0.027, 0.049, 0.042), 0.04, 0.011),
             ((0.007, 0.013, 0.102), (0.041, 0.030, 0.042), -0.09, 0.012)]
    for side in (-1, 1):
        parts.extend([((side * 0.052, -0.013, 0.043), (0.040, 0.040, 0.042), side * 0.13, 0.024),
                      ((side * 0.096, 0.035 + side * 0.004, -0.007), (0.030, 0.041, 0.021), side * -0.26, 0.012)])
    shape = joined(p, parts)
    for side in (-1, 1):
        hollow = ellipsoid(p, (side * 0.104, 0.039 + side * 0.004, 0.013),
                           (0.018, 0.027, 0.0115), side * -0.28)
        shape = -soften(-shape, hollow, 0.0038)
        socket = ellipsoid(p, (side * 0.039, 0.065 + side * 0.0015, 0.090),
                           (0.023, 0.024, 0.030), side * 0.14)
        shape = -soften(-shape, socket, 0.0040)
        top_lid = ellipsoid(p, (side * 0.039, 0.087 + side * 0.0015, 0.069),
                            (0.024, 0.0095, 0.013), side * 0.08)
        low_lid = ellipsoid(p, (side * 0.039, 0.042 + side * 0.0015, 0.066),
                            (0.022, 0.008, 0.012), side * 0.08)
        shape = soften(soften(shape, top_lid, 0.0045), low_lid, 0.0040)
    return shape


@dataclass
class Lock:
    control: tuple
    width: tuple
    depth: tuple

    def surface(self, time, angle, rise=0):
        t = np.asarray(time)[..., None]
        a, b, c, d = np.asarray(self.control)
        point = (1-t)**3 * a + 3*t*(1-t)**2 * b + 3*t*t*(1-t)*c + t**3*d
        tangent = (1-t)**2 * (b-a) + 2*t*(1-t)*(c-b) + t*t*(d-c)
        tangent /= np.linalg.norm(tangent, axis=-1, keepdims=True)
        front = np.array((0, 0, 1)) - tangent * tangent[..., 2:3]
        front /= np.linalg.norm(front, axis=-1, keepdims=True)
        across = np.cross(front, tangent)
        keys = (0, 0.32, 0.66, 1)
        depth = np.interp(t, keys, self.depth) + rise
        width = np.interp(t, keys, self.width) + rise
        return point + np.cos(angle)[..., None] * front * depth + np.sin(angle)[..., None] * across * width


def lock_mesh(name, material, lock, levels=17, sides=18):
    grid = np.arange(sides)
    angle = grid * (2 * math.pi / sides)
    points = lock.surface(np.linspace(0, 1, levels)[:, None], angle[None, :]).reshape(-1, 3)
    rings = np.arange(levels - 1)[:, None] * sides
    a, b = rings + grid, rings + (grid + 1) % sides
    faces = np.vstack([np.stack([a, a+sides, b], axis=-1).reshape(-1, 3),
                       np.stack([a+sides, b+sides, b], axis=-1).reshape(-1, 3)])
    return Mesh(name, material, points, faces, vertex_normals(points, faces))


def dressed_head(companion):
    detail = 1.38 if companion else 1
    yield sculpt("Face", "Skin", face, (-0.134, -0.205, -0.093), (0.135, 0.156, 0.152), 0.0040 * detail)

    hair = [((-0.005, 0.063, -0.043), (0.092, 0.089, 0.058), 0.09, 0),
            ((-0.074, 0.096, 0.021), (0.021, 0.040, 0.031), -0.31, 0.014),
            ((0.074, 0.090, 0.015), (0.019, 0.034, 0.034), 0.36, 0.010),
            ((-0.081, 0.027, -0.028), (0.021, 0.035, 0.027), -0.42, 0.013),
            ((0.082, 0.029, -0.039), (0.019, 0.034, 0.031), 0.47, 0.013)]

    def hair_shell(p):
        inner = ellipsoid(p, (0, 0.047, -0.014), (0.087, 0.103, 0.073))
        return np.maximum(joined(p, hair), -inner)

    yield sculpt("CroppedHair", "Hair", hair_shell, (-0.111, -0.035, -0.108), (0.113, 0.161, 0.059), 0.0056 * detail)

    def cap(p):
        x, y, z = p
        fabric = soften(ellipsoid(p, (-0.019, 0.127, -0.023), (0.111, 0.064, 0.095), -0.13),
                        ellipsoid(p, (-0.067, 0.154, -0.024), (0.062, 0.032, 0.085), 0.10), 0.019)
        brim = 0.109 - 0.095*x + 0.11*z
        return np.maximum(fabric, brim - y)

    yield sculpt("FeltCap", "Cap", cap, (-0.143, 0.080, -0.126), (0.116, 0.202, 0.088), 0.0058 * detail)

    def band(p):
        x, y, z = p
        ring = np.sqrt(((x + 0.011)/0.101)**2 + ((z + 0.021)/0.084)**2)
        height = y - (0.111 - 0.095*x + 0.11*z)
        return np.sqrt(((ring - 1)*0.090)**2 + (height*0.76)**2) - 0.0068

    yield sculpt("RolledCapBand", "Band", band, (-0.121, 0.087, -0.112), (0.100, 0.143, 0.073), 0.0046 * detail)
    yield sculpt("CopperPin", "Brass", lambda p: ellipsoid(p, (-0.047, 0.140, 0.065), (0.021, 0.0092, 0.0082), 0.60),
                 (-0.071, 0.121, 0.054), (-0.023, 0.160, 0.076), 0.0022)

    body = [((0, -0.234, -0.008), (0.169, 0.111, 0.083), 0, 0),
            ((-0.074, -0.185, -0.018), (0.089, 0.055, 0.065), 0.25, 0.018),
            ((0.076, -0.185, -0.016), (0.093, 0.053, 0.064), -0.22, 0.018)]
    yield sculpt("WoolCoat", "Coat", lambda p: joined(p, body), (-0.181, -0.353, -0.098), (0.183, -0.118, 0.084), 0.0069 * detail)
    scarf = Lock(((-0.109, -0.166, 0.037), (-0.040, -0.115, 0.116), (0.053, -0.177, 0.092), (0.107, -0.142, 0.029)),
                 (0.015, 0.027, 0.024, 0.013), (0.014, 0.021, 0.022, 0.014))
    yield lock_mesh("WrappedScarf", "Scarf", scarf, 33, 27)
    fold = Lock(((-0.088, -0.170, 0.058), (-0.041, -0.132, 0.122), (0.042, -0.179, 0.099), (0.089, -0.156, 0.059)),
                (0.003, 0.005, 0.006, 0.002), (0.002, 0.004, 0.003, 0.002))
    yield lock_mesh("ScarfFold", "ScarfEdge", fold, 31, 13)

    tail = Lock(((0.064, -0.142, 0.069), (0.061, -0.175, 0.090), (0.041, -0.230, 0.079), (0.022, -0.267, 0.063)),
                (0.011, 0.026, 0.025, 0.021), (0.008, 0.014, 0.010, 0.0035))
    yield lock_mesh("ScarfTail", "Scarf", tail, 23, 24)
    smile = Lock(((-0.033, -0.056, 0.084), (-0.013, -0.068, 0.102), (0.022, -0.069, 0.104), (0.045, -0.053, 0.079)),
                 (0.0012, 0.0038, 0.0040, 0.0010), (0.0014, 0.0026, 0.0029, 0.0012))
    yield lock_mesh("Smile", "Lip", smile)


def rotation(x, y, z=0):
    s, c = np.sin(np.radians((x, y, z))), np.cos(np.radians((x, y, z)))
    rx = np.array(((1, 0, 0), (0, c[0], -s[0]), (0, s[0], c[0])))
    ry = np.array(((c[1], 0, s[1]), (0, 1, 0), (-s[1], 0, c[1])))
    rz = np.array(((c[2], -s[2], 0), (s[2], c[2], 0), (0, 0, 1)))
    return ry @ rx @ rz


def affine(linear, offset):
    transform = np.eye(4)
    transform[:3, :3] = linear
    transform[:3, 3] = offset
    return transform


def eye_gaze(companion):
    meshes = list(eye_meshes())
    scale = np.array((2.05, 2.26, 1.65))
    gaze = rotation(15 if companion else 19, -10 if companion else 4)
    for side, name in ((-1, "Left"), (1, "Right")):
        center = np.array((side * 0.039 + 0.002, 0.065 + side * 0.0015, 0.061))
        for material, (points, normals, triangles, colors) in meshes:
            transform = affine(gaze @ np.diag(scale), center + gaze @ (scale * (0, 0, IRIS_Z)))
            yield Mesh(material + name, material, points - (0, 0, IRIS_Z), triangles, normals,
                       colors if len(colors) else None, transform)


def groom_locks(companion):
    for side in (-1, 1):
        if companion:
            control = ((side * 0.008, -0.023, 0.098), (side * 0.033, -0.025, 0.105),
                       (side * 0.052, -0.063, 0.098), (side * 0.060, -0.069, 0.070))
        else:
            control = ((side * 0.009, -0.016, 0.094), (side * 0.026, -0.032, 0.111),
                       (side * 0.047, -0.059, 0.108), (side * 0.072, -0.045 + side*0.003, 0.074))
        mustache = Lock(control, (0.006, 0.018, 0.015, 0.0007), (0.006, 0.013, 0.010, 0.0007))
        yield "Mustache", mustache, 92 if companion else 260
        brow = Lock(((side * 0.018, 0.092, 0.068), (side * 0.031, 0.104 + side * 0.005, 0.073),
                     (side * 0.053, 0.102, 0.060), (side * 0.068, 0.083, 0.048)),
                    (0.0025, 0.0063, 0.005, 0.0006), (0.003, 0.0058, 0.0049, 0.0007))
        yield "Brow", brow, 28 if companion else 42
        sideburn = Lock(((side * 0.069, 0.115, 0.041), (side * 0.065, 0.088, 0.062),
                         (side * 0.097, 0.079, 0.042), (side * 0.089, 0.055, 0.018)),
                        (0.004, 0.013, 0.010, 0.0006), (0.003, 0.0075, 0.005, 0.0006))
        yield "Temple", sideburn, 53 if not companion else 18


def actor(companion):
    transform = (affine(rotation(4, 2, -7) @ np.diag((1.17, 1.03, 1.09)), (0.232, 0.052, -0.164)) if companion else
                 affine(rotation(7, 18, 8), (-0.014, -0.004, 0.020)))
    suffix = "Companion" if companion else "Guide"
    palette = {"Skin": "CompanionSkin", "Hair": "CompanionHair", "Cap": "CompanionCap", "Band": "CompanionBand",
               "Coat": "CompanionCoat", "Scarf": "CompanionScarf", "ScarfEdge": "CompanionFold"} if companion else {}
    meshes = [*dressed_head(companion), *eye_gaze(companion)]
    if companion:
        beard = Lock(((-0.049, -0.053, 0.071), (-0.029, -0.110, 0.111),
                      (0.028, -0.112, 0.114), (0.055, -0.050, 0.071)),
                     (0.0045, 0.014, 0.015, 0.005), (0.005, 0.011, 0.012, 0.004))
        meshes.append(lock_mesh("Beard", "Hair", beard, 24, 20))
    rng = np.random.default_rng(998 if companion else 815)
    groups = {name: [] for name in ("Fiber", "SilverFiber", "BrowFiber", "CompanionFiber")}
    for index, (kind, lock, count) in enumerate(groom_locks(companion)):
        meshes.append(lock_mesh(f"{kind}{index}", "Brow" if kind == "Brow" else "Hair", lock))
        for _ in range(count):
            start = rng.uniform(0.0, 0.60)
            time = np.linspace(start, min(start + rng.uniform(0.24, 0.59), 0.997), 5)
            angle = rng.uniform(-1.43, 1.43) + rng.uniform(-0.16, 0.16) * np.linspace(0, 1, 5)
            if kind == "Brow":
                material = "BrowFiber"
            elif companion:
                material = "CompanionFiber"
            else:
                material = "SilverFiber" if rng.random() < 0.23 else "Fiber"
            strand = lock.surface(time, angle, rng.uniform(0.00005, 0.00085))
            groups[material].append(strand @ transform[:3, :3].T + transform[:3, 3])
    moved = []
    for mesh in meshes:
        if companion and mesh.name in ("CopperPin", "RolledCapBand"):
            continue
        placement = transform if mesh.transform is None else transform @ mesh.transform
        if companion and mesh.name == "WoolCoat":
            placement = transform @ affine(np.diag((1.45, 1.12, 1.16)), (0.012, 0.029, 0))
        moved.append(replace(mesh, name=mesh.name + suffix, material=palette.get(mesh.material, mesh.material), transform=placement))
    return moved, {name: np.asarray(curves) for name, curves in groups.items() if curves}


def backdrop():
    """Low-contrast foliage shapes baked into a shared distant color mesh."""
    columns, rows = 58, 42
    x, y = np.meshgrid(np.linspace(-1.43, 1.43, columns), np.linspace(-0.84, 0.93, rows))
    shade = np.zeros(x.shape + (3,)) + (0.018, 0.038, 0.026)
    rng = np.random.default_rng(3779)
    for _ in range(83):
        px, py = rng.uniform((-1.15, -0.82), (1.38, 0.80))
        radius = rng.uniform(0.020, 0.115)
        gain = math.exp(-((px - 0.46)**2 + (py - 0.28)**2) / 0.50) * 0.9 + 0.20
        spot = np.exp(-((x-px)**2 + (y-py)**2) / radius**2) * gain * rng.uniform(0.022, 0.108)
        shade += spot[..., None] * rng.uniform((0.16, 0.58, 0.09), (0.66, 1.0, 0.40))
    for center, tilt, radius in ((-0.53, 0.10, 0.049), (-0.33, -0.13, 0.046), (0.29, -0.12, 0.048), (0.58, 0.25, 0.066)):
        shade *= (1 - 0.46*np.exp(-((x - center - tilt*y) / radius)**2))[..., None]
    grid = np.arange(rows * columns).reshape(rows, columns)
    a, b, c, d = grid[:-1, :-1], grid[:-1, 1:], grid[1:, 1:], grid[1:, :-1]
    faces = np.concatenate((np.stack((a, b, c), -1).reshape(-1, 3), np.stack((a, c, d), -1).reshape(-1, 3)))
    return Mesh("Woodland", "Foliage", np.column_stack((x.ravel(), y.ravel(), np.full(x.size, -0.79))),
                faces, np.tile((0, 0, 1), (x.size, 1)), shade.reshape(-1, 3))


def mesh_usd(mesh):
    attribute = ''
    if mesh.colors is not None:
        attribute += f'\n    color3f[] primvars:displayColor = [{", ".join(map(tuple_text, mesh.colors))}] (interpolation = "vertex")'
    if mesh.transform is not None:
        matrix = ", ".join(map(tuple_text, mesh.transform.T))
        attribute += f'''\n    matrix4d xformOp:transform = ({matrix})
    uniform token[] xformOpOrder = ["xformOp:transform"]'''
    return f'''def Mesh "{mesh.name}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token subdivisionScheme = "none"
    int[] faceVertexCounts = [{", ".join(["3"] * len(mesh.faces))}]
    int[] faceVertexIndices = [{", ".join(map(str, mesh.faces.ravel()))}]
    point3f[] points = [{", ".join(map(tuple_text, mesh.points))}]
    normal3f[] normals = [{", ".join(map(tuple_text, mesh.normals))}] (interpolation = "vertex"){attribute}
    rel material:binding = </{mesh.material}>
}}'''


def fiber_radius(name):
    return 0.00023 if name == "SilverFiber" else 0.00035


def curves_usd(name, strands):
    return f'''def BasisCurves "Groom{name}" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token type = "linear"
    int[] curveVertexCounts = [{", ".join([str(strands.shape[1])] * len(strands))}]
    point3f[] points = [{", ".join(map(tuple_text, strands.reshape(-1, 3)))}]
    float[] widths = [{2*fiber_radius(name)}] (interpolation = "constant")
    rel material:binding = </{name}>
}}'''


def camera():
    yaw, pitch = map(math.radians, (YAW, PITCH))
    back = np.array((math.cos(pitch)*math.sin(yaw), math.sin(pitch), math.cos(pitch)*math.cos(yaw)))
    eye = np.array(TARGET) + DISTANCE * back
    return {"target": TARGET, "eye": eye, "verticalFov": FOV,
            "near": max(DISTANCE - SCENE_RADIUS*2, (DISTANCE + SCENE_RADIUS*2)*0.001),
            "far": DISTANCE + SCENE_RADIUS*2}


def camera_usd(camera, aspect):
    back = (camera["eye"] - camera["target"]) / DISTANCE
    right = np.cross((0, 1, 0), back)
    right /= np.linalg.norm(right)
    up = np.cross(back, right)
    matrix = [(*right, 0), (*up, 0), (*back, 0), (*camera["eye"], 1)]
    aperture = 70 * math.tan(math.radians(FOV / 2))
    return f'''def Camera "PortraitCamera" {{
    float focalLength = 35
    float horizontalAperture = {aperture * aspect}
    float verticalAperture = {aperture}
    float2 clippingRange = {tuple_text((camera["near"], camera["far"]))}
    matrix4d xformOp:transform = ({", ".join(map(tuple_text, matrix))})
    uniform token[] xformOpOrder = ["xformOp:transform"]
}}'''


def materials():
    result = eye_materials()
    result.append('''def Material "Foliage" {
    token outputs:surface.connect = </Foliage/P.outputs:surface>
    def Shader "P" {
        uniform token info:id = "UsdPreviewSurface"
        float inputs:roughness = 1
        color3f inputs:diffuseColor.connect = </Foliage/Color.outputs:result>
    }
    def Shader "Color" {
        uniform token info:id = "UsdPrimvarReader_float3"
        token inputs:varname = "displayColor"
        float3 outputs:result
    }
}''')
    for name, (color, roughness) in LOOKS.items():
        body, custom, ior = "", "", 1.5
        if name in ("Skin", "CompanionSkin"):
            ior = 1.4
            body = f'''float inputs:subsurface_weight = 0.94
        float inputs:subsurface_radius = {SCATTER[0]}
        color3f inputs:subsurface_radius_scale = {tuple_text(np.asarray(SCATTER)/SCATTER[0])}
        color3f inputs:subsurface_color = {tuple_text(color)}'''
        elif name.endswith("Fiber"):
            custom = "custom float prism:fiberCuticleTilt = 2.5"
        elif name == "Brass":
            body = "float inputs:base_metalness = 1"
        elif name in ("Cap", "Band", "Coat", "Scarf", "ScarfEdge", "CompanionCap", "CompanionBand",
                      "CompanionCoat", "CompanionScarf", "CompanionFold"):
            body = "float inputs:fuzz_weight = 0.32\n        float inputs:fuzz_roughness = 0.6"
        result.append(usd_material(name, color, roughness, ior, body, custom))
    return result


def scene_usd(meshes, groom, aspect):
    scene = ['#usda 1.0\n(\n    metersPerUnit = 1\n    upAxis = "Y"\n)', *materials(), camera_usd(camera(), aspect)]
    scene.extend(mesh_usd(mesh) for mesh in meshes)
    scene.extend(curves_usd(name, strands) for name, strands in groom.items())
    for number, (position, radius, radiance) in enumerate(LAMPS):
        scene.append(f'''def SphereLight "Lamp{number}" {{
    float inputs:radius = {radius}
    float inputs:intensity = {max(radiance)}
    color3f inputs:color = {tuple_text(np.asarray(radiance)/max(radiance))}
    double3 xformOp:translate = {tuple_text(position)}
    uniform token[] xformOpOrder = ["xformOp:translate"]
}}''')
    return "\n\n".join(scene) + "\n"


def reference_mesh(mi, mesh):
    name = mesh.material
    props = mi.Properties()
    if name in ("Skin", "CompanionSkin"):
        albedo = np.array(LOOKS[name][0])
        scatter = 1 - np.exp(-5.09406*albedo + 2.61188*albedo**2 - 4.31805*albedo**3)
        extinction = 1 / (np.asarray(SCATTER) * np.sqrt(3*(1-scatter)))
        props["interior"] = mi.load_dict({"type": "homogeneous", "albedo": rgb(scatter),
                                          "sigma_t": rgb(extinction/extinction.max()), "scale": float(extinction.max())})
        bsdf = {"type": "roughdielectric", "distribution": "ggx", "alpha": LOOKS[name][1]**2, "int_ior": 1.4, "ext_ior": 1.0}
    elif name == "Cornea":
        bsdf = {"type": "roughdielectric", "distribution": "ggx", "alpha": CORNEA_ROUGHNESS**2,
                "int_ior": CORNEA_IOR, "ext_ior": 1.0}
    elif name == "Brass":
        bsdf = {"type": "roughconductor", "distribution": "ggx", "alpha": LOOKS[name][1]**2,
                "material": "Cu", "specular_reflectance": rgb((0.90, 0.86, 0.72))}
    else:
        color = {"Pupil": PUPIL_COLOR, "Sclera": SCLERA_COLOR}.get(name, LOOKS.get(name, ((1, 1, 1), 0.7))[0])
        reflectance = {"type": "mesh_attribute", "name": "vertex_color"} if mesh.colors is not None else rgb(color)
        bsdf = {"type": "diffuse", "reflectance": reflectance}
    props["bsdf"] = mi.load_dict(bsdf)
    shape = mi.Mesh(mesh.name, len(mesh.points), len(mesh.faces), props=props, has_vertex_normals=True)
    points, normals = mesh.points, mesh.normals
    if mesh.transform is not None:
        linear = mesh.transform[:3, :3]
        points = points @ linear.T + mesh.transform[:3, 3]
        normals = normals @ np.linalg.inv(linear)
        normals /= np.linalg.norm(normals, axis=1, keepdims=True)
    params = mi.traverse(shape)
    params["vertex_positions"] = points.ravel()
    params["vertex_normals"] = normals.ravel()
    params["faces"] = mesh.faces.ravel()
    params.update()
    if mesh.colors is not None:
        shape.add_attribute("vertex_color", 3, mesh.colors.ravel())
    return shape


def reference_masks(mi, dr, scene, width, height, labels):
    """Classify primary hits at the center of each comparison pixel."""
    view = camera()
    position = np.asarray(view["eye"])
    front = TARGET - position
    front /= np.linalg.norm(front)
    right = np.cross(front, (0, 1, 0))
    right /= np.linalg.norm(right)
    up = np.cross(right, front)
    step = 2 * math.tan(math.radians(FOV / 2)) / height
    x, y = np.meshgrid(np.arange(width) + 0.5 - width / 2, height / 2 - np.arange(height) - 0.5)
    directions = front + (x[..., None] * right + y[..., None] * up) * step
    directions /= np.linalg.norm(directions, axis=-1, keepdims=True)
    rays = mi.Ray3f(mi.Point3f(*position.tolist()), mi.Vector3f(*directions.reshape(-1, 3).astype(np.float32).T))
    hits = scene.ray_intersect(rays)
    groups = {name: dr.full(mi.Bool, False, width * height) for name in ("skin", "fiber", "cornea")}
    for shape in scene.shapes():
        category = labels.get(shape.id())
        if category is not None:
            groups[category] |= hits.shape == mi.ShapePtr(shape)
    return np.stack([np.asarray(group).reshape(height, width) for group in groups.values()], axis=-1)


def make_reference(args, meshes, groom):
    import drjit as dr
    import mitsuba as mi

    if mi.__version__ != MITSUBA_VERSION:
        raise ValueError(f"install Mitsuba {MITSUBA_VERSION}, found {mi.__version__}")
    mi.set_variant("llvm_ad_rgb")
    dr.set_thread_count(args.threads)
    scene = {"type": "scene", "integrator": {"type": "volpathmis", "max_depth": 24, "rr_depth": 8},
             "sky": {"type": "constant", "radiance": rgb(SKY)}}
    labels = {}
    for mesh in meshes:
        scene[mesh.name] = reference_mesh(mi, mesh)
        if mesh.material in ("Skin", "CompanionSkin"):
            labels[mesh.name] = "skin"
        elif mesh.material == "Cornea":
            labels[mesh.name] = "cornea"
    for name, strands in groom.items():
        path = args.output / f"{name}.txt"
        radius = fiber_radius(name)
        path.write_text("\n\n".join("\n".join(" ".join(f"{a:.8f}" for a in (*point, radius))
                                              for point in strand) for strand in strands) + "\n", encoding="ascii")
        color, roughness = LOOKS[name]
        labels[name] = "fiber"
        scene[name] = {"type": "linearcurve", "filename": str(path),
                       "bsdf": {"type": "hair", "int_ior": 1.5, "ext_ior": 1.0, "scale_tilt": 2.5,
                                "longitudinal_roughness": roughness, "azimuthal_roughness": roughness,
                                "sigma_a": rgb(-0.5 * np.log(color))}}
    for number, (position, radius, power) in enumerate(LAMPS):
        scene[f"Lamp{number}"] = {"type": "sphere", "center": position, "radius": radius,
                                  "emitter": {"type": "area", "radiance": rgb(power)}}
    scene = mi.load_dict(scene)
    mask = reference_masks(mi, dr, scene, args.width, args.height, labels)
    write_png(args.output / "materials.png", mask.astype(float))
    print(dict(zip(("skin", "fiber", "cornea"), map(int, mask.sum(axis=(0, 1))))), flush=True)
    if args.reference:
        radiance, even, odd = render_job(mi, scene, sensor(mi, camera(), args.width, args.height), args.spp, 16, 73)
        write_png(args.output / "mitsuba.png", display_image(radiance))
        if args.spp > 16:
            write_png(args.output / "mitsuba-even.png", display_image(even))
            write_png(args.output / "mitsuba-odd.png", display_image(odd))


def render_prism(args, asset):
    output = args.output / "prism.pam"
    command = [str(args.driver.resolve()), str(asset), str(output), str(args.width), str(args.height), str(args.frames),
               "-target", *map(str, TARGET), "-distance", str(DISTANCE), "-radius", str(SCENE_RADIUS),
               "-yaw", str(YAW), "-pitch", str(PITCH), "-fov", str(FOV), "-samples", str(args.samples),
               "-sky", *map(str, SKY), "-shader-cache", str(args.shader_cache or args.output / "shader-cache")]
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    (args.output / "prism.log").write_text(result.stdout, encoding="utf-8")
    result.check_returncode()
    profile = next((json.loads(line[8:]) for line in result.stdout.splitlines() if line.startswith("profile ")), None)
    if profile is None or any(line.startswith("error ") for line in result.stdout.splitlines()):
        raise RuntimeError(result.stdout)
    return read_netpbm(output)[:, :, :3], profile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--shader-cache", type=Path)
    parser.add_argument("--reference", action="store_true")
    parser.add_argument("--masks", action="store_true", help="Classify material pixels without path tracing")
    parser.add_argument("--width", type=int, default=640)
    parser.add_argument("--height", type=int, default=424)
    parser.add_argument("--spp", type=int, default=384)
    parser.add_argument("--samples", type=int, default=4)
    parser.add_argument("--frames", type=int, default=35)
    parser.add_argument("--threads", type=int, default=4)
    args = parser.parse_args()
    if min(args.width, args.height, args.spp, args.samples, args.frames, args.threads) < 1:
        parser.error("sizes, sample counts, frames and threads must be positive")
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    guide, guide_groom = actor(False)
    companion, companion_groom = actor(True)
    meshes = [*guide, *companion, backdrop()]
    groom = guide_groom.copy()
    for name, strands in companion_groom.items():
        groom[name] = np.concatenate((groom[name], strands)) if name in groom else strands
    asset = args.output / "WoodlandPortrait.usda"
    asset.write_text(scene_usd(meshes, groom, args.width / args.height), encoding="ascii")
    print(f"{asset} ({sum(len(mesh.faces) for mesh in meshes)} mesh triangles, "
          f"{sum(len(strands) for strands in groom.values())} strands)", flush=True)
    reference = args.output / "mitsuba.png"
    if args.reference or args.masks:
        make_reference(args, meshes, groom)
    if args.driver:
        image, profile = render_prism(args, asset)
        write_png(args.output / "prism.png", image)
        results = {"profile": profile}
        if reference.exists():
            target = read_png(reference)
            if target.shape == image.shape:
                # Crop the portraits away from most of the forest background.
                top, bottom = (round(image.shape[0] * ratio) for ratio in (0.05, 0.84))
                left, right = (round(image.shape[1] * ratio) for ratio in (0.07, 0.85))
                crop = np.s_[top:bottom, left:right]
                results.update(rgb_mae=float(np.abs(target - image).mean()), ssim=ssim(target, image),
                               portrait_rgb_mae=float(np.abs(target[crop] - image[crop]).mean()),
                               portrait_ssim=ssim(target[crop], image[crop]))
                material_mask = args.output / "materials.png"
                if material_mask.exists():
                    masks = read_png(material_mask) > 0.5
                    if masks.shape == image.shape:
                        split = [args.output / f"mitsuba-{part}.png" for part in ("even", "odd")]
                        noise = None
                        if all(path.exists() for path in split):
                            even, odd = map(read_png, split)
                            if even.shape == odd.shape == image.shape:
                                noise = np.abs(even - odd)
                        results["materials"] = {
                            name: {"pixels": int(mask.sum()), "rgb_mae": float(np.abs(target[mask] - image[mask]).mean())}
                            for name, mask in zip(("skin", "fiber", "cornea"), masks.transpose(2, 0, 1)) if mask.any()
                        }
                        if noise is not None:
                            for name, mask in zip(("skin", "fiber", "cornea"), masks.transpose(2, 0, 1)):
                                if name in results["materials"]:
                                    results["materials"][name]["reference_halves_mae"] = float(noise[mask].mean())
        (args.output / "comparison.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
        print(json.dumps({key: value for key, value in results.items() if key != "profile"}), flush=True)


if __name__ == "__main__":
    main()
