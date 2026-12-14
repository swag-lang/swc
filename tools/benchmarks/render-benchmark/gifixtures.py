"""Builds the small, texture-free scenes of the GI benchmark."""

import json
import math
import struct
import tempfile
from pathlib import Path


def room(half_width, left, right):
    """Five inward facing walls with an open front for the camera, in meters."""
    return [
        ((0, 0, 0), (0, 0, 1), (half_width, 0, 0), 0),
        ((0, 2, 0), (half_width, 0, 0), (0, 0, 1), 0),
        ((0, 1, -1), (half_width, 0, 0), (0, 1, 0), 0),
        ((-half_width, 1, 0), (0, 1, 0), (0, 0, 1), left),
        ((half_width, 1, 0), (0, 0, 1), (0, 1, 0), right),
    ]


def geometry(name):
    white = (0.72, 0.72, 0.72)
    if name == "color-bleed":
        return room(1, 1, 2), [white, (0.73, 0.04, 0.035), (0.05, 0.64, 0.08)]
    if name == "thin-divider":
        front = ((0, 1, 1), (0, 1, 0), (2, 0, 0), 0)
        # Overlap the outer walls so a ray cannot pass through a shared edge.
        divider = ((0, 1, 0), (0, 1.125, 0), (0, 0, 1.125), 0)
        return room(2, 0, 0) + [front, divider], [white]
    if name in ("sky-aperture", "sky-sealed"):
        floor, _, back, left, right = room(1, 0, 0)
        front = ((0, 1, 1), (0, 1, 0), (1, 0, 0), 0)
        # Leave a square skylight from -0.5 to 0.5 along X and Z.
        ceiling = [
            ((0, 2, -0.75), (0, 0, 0.25), (1, 0, 0), 0),
            ((0, 2, 0.75), (0, 0, 0.25), (1, 0, 0), 0),
            ((-0.75, 2, 0), (0, 0, 0.5), (0.25, 0, 0), 0),
            ((0.75, 2, 0), (0, 0, 0.5), (0.25, 0, 0), 0),
        ]
        if name == "sky-sealed":
            ceiling.append(((0, 2, 0), (0, 0, 0.5), (0.5, 0, 0), 0))
        return [floor, back, left, right, front, *ceiling], [white]
    raise ValueError(f"unknown generated GI scene: {name}")


def make_glb(name):
    faces, colors = geometry(name)
    data = bytearray()
    views, accessors, primitives = [], [], []

    def accessor(values, components, component_type, fmt, bounds=False):
        contents = struct.pack("<" + fmt * (len(values) * components), *(column for row in values for column in row))
        views.append({"buffer": 0, "byteOffset": len(data), "byteLength": len(contents)})
        data.extend(contents)
        data.extend(b"\0" * (-len(data) % 4))
        result = {"bufferView": len(views) - 1, "componentType": component_type, "count": len(values),
                  "type": "VEC3" if components == 3 else "SCALAR"}
        if bounds:
            result.update(min=[min(axis) for axis in zip(*values)], max=[max(axis) for axis in zip(*values)])
        accessors.append(result)
        return len(accessors) - 1

    for center, u, v, material in faces:
        positions = [tuple(c + du * a + dv * b for c, a, b in zip(center, u, v))
                     for du, dv in ((-1, -1), (1, -1), (1, 1), (-1, 1))]
        ux, uy, uz = u
        vx, vy, vz = v
        normal = (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)
        length = math.hypot(*normal)
        normals = [tuple(n / length for n in normal)] * 4
        primitives.append({
            "attributes": {"POSITION": accessor(positions, 3, 5126, "f", bounds=True),
                           "NORMAL": accessor(normals, 3, 5126, "f")},
            "indices": accessor([(i,) for i in (0, 1, 2, 0, 2, 3)], 1, 5123, "H"),
            "material": material,
        })

    materials = [{"doubleSided": name == "thin-divider",
                  "pbrMetallicRoughness": {"baseColorFactor": [*color, 1], "metallicFactor": 0, "roughnessFactor": 1}}
                 for color in colors]
    model = {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
             "meshes": [{"primitives": primitives}], "buffers": [{"byteLength": len(data)}],
             "bufferViews": views, "accessors": accessors, "materials": materials}
    encoded = json.dumps(model, separators=(",", ":")).encode("utf-8")
    encoded += b" " * (-len(encoded) % 4)
    return (struct.pack("<4sIIII", b"glTF", 2, 28 + len(encoded) + len(data), len(encoded), 0x4E4F534A)
            + encoded + struct.pack("<II", len(data), 0x004E4942) + data)


def materialize(name, path):
    """Writes a generated scene to the benchmark corpus."""
    data = make_glb(name)
    if path.is_file() and path.read_bytes() == data:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as scratch:
        partial = Path(scratch) / path.name
        partial.write_bytes(data)
        partial.replace(path)
