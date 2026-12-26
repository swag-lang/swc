"""Generate a small static fur fixture from the pinned Khronos Fox asset."""

import argparse
import hashlib
from pathlib import Path

import numpy as np
from PIL import Image

from benchimage import srgb_to_linear
from gireference import gltf_document, normalized_rows, world_primitives
from organic import tuple_text


FOX_SHA256 = "d97044e701822bac5a62696459b27d7b375aada5de8574ed4362edbba94771f7"
ATTRIBUTION = """# Source: Khronos glTF-Sample-Assets, Fox.
# Model: PixelMannen (CC0 1.0).
# Rig and animation: tomkranis; glTF conversion: AsoboStudio and scurest (CC BY 4.0).
# Adaptation: rest pose, normalized size, and a procedural groom. No animation is exported.
# https://github.com/KhronosGroup/glTF-Sample-Assets/tree/e124e8d8d7330a5372bc2b4d00d39a4a9d7997ea/Models/Fox
"""


def array_text(values):
    return ", ".join(tuple_text(row) for row in values)


def load_fox(source, folder):
    if hashlib.sha256(source.read_bytes()).hexdigest() != FOX_SHA256:
        raise ValueError(f"{source} is not the Fox.glb pinned by scenes.json")
    document = gltf_document(source)
    model, = world_primitives(document, source.parent)
    image = document["bufferViews"][document["images"][0]["bufferView"]]
    begin = image.get("byteOffset", 0)
    texture = folder / "FoxBase.png"
    texture.write_bytes(document["binary"][begin:begin + image["byteLength"]])
    positions = model["positions"]
    low, high = positions.min(axis=0), positions.max(axis=0)
    center = (low + high) * 0.5
    scale = 1.65 / (high - low).max()
    model["positions"] = (positions - center) * scale
    with Image.open(texture) as pixels:
        linear = srgb_to_linear(np.asarray(pixels.convert("RGB"), np.float64) / 255)
    return model, linear


def coat(model, linear, count):
    generator = np.random.default_rng(42)
    positions, indices = model["positions"], model["indices"]
    triangles = positions[indices]
    area = np.linalg.norm(np.cross(triangles[:, 1] - triangles[:, 0], triangles[:, 2] - triangles[:, 0]), axis=1)
    chosen = indices[generator.choice(len(indices), size=count, p=area / area.sum())]
    coordinates = generator.random((count, 2))
    radial = np.sqrt(coordinates[:, 0])
    weights = np.column_stack((1 - radial, radial * (1 - coordinates[:, 1]), radial * coordinates[:, 1]))

    def interpolate(values):
        return np.sum(values[chosen] * weights[:, :, None], axis=1)

    roots = interpolate(positions)
    axis = normalized_rows(interpolate(model["normals"]))
    uv = interpolate(model["texcoords"])
    height, width = linear.shape[:2]
    colors = linear[np.clip((uv[:, 1] * height).astype(int), 0, height - 1),
                    np.clip((uv[:, 0] * width).astype(int), 0, width - 1)]
    # Keep narrow dark facial features visible. The tail has a longer guard coat.
    highest = positions[:, 1] > positions[:, 1].max() * 0.75
    tailward = -np.sign(positions[highest, 2].mean())
    length = np.where(tailward * roots[:, 2] > 0.32, 0.069, 0.033)
    length *= np.where(roots[:, 1] > 0.24, 0.53, 1)
    length *= generator.uniform(0.65, 1.3, count)
    length *= np.where(colors.max(axis=1) < 0.07, 0.30, 1)
    growth = np.broadcast_to(np.array([0, -0.22, tailward]), axis.shape)
    sweep = normalized_rows(growth - axis * (axis * growth).sum(axis=1, keepdims=True))
    points = []
    for t in (0, 0.5, 1):
        # The root begins below the surface and the tip lies down along the coat.
        point = roots - 0.0015 * axis + (axis * t * 0.56 + sweep * t * t * 0.80) * length[:, None]
        points.append(point)
    return np.stack(points, axis=1), np.sqrt(np.clip(colors, 0.003, 1))


def write_stage(folder, model, curves, colors):
    texcoords = model["texcoords"].copy()
    texcoords[:, 1] = 1 - texcoords[:, 1]
    count = len(curves)
    faces = len(model["indices"])
    path = folder / "FoxGroom.usda"
    path.write_text(f'''#usda 1.0
{ATTRIBUTION}
(
    metersPerUnit = 1
    upAxis = "Y"
)

def Mesh "Fox" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token subdivisionScheme = "none"
    int[] faceVertexCounts = [{", ".join(["3"] * faces)}]
    int[] faceVertexIndices = [{", ".join(map(str, model["indices"].ravel()))}]
    point3f[] points = [{array_text(model["positions"])}]
    normal3f[] normals = [{array_text(model["normals"])}] (interpolation = "vertex")
    float2[] primvars:st = [{array_text(texcoords)}] (interpolation = "vertex")
    rel material:binding = </Undercoat>
}}

def BasisCurves "Groom" (prepend apiSchemas = ["MaterialBindingAPI"]) {{
    uniform token type = "linear"
    int[] curveVertexCounts = [{", ".join([str(curves.shape[1])] * count)}]
    point3f[] points = [{array_text(curves.reshape(-1, 3))}]
    float[] widths = [{", ".join(["0.0038, 0.0023, 0.0005"] * count)}] (interpolation = "varying")
    color3f[] primvars:displayColor = [{array_text(colors)}] (interpolation = "uniform")
    rel material:binding = </Fiber>
}}

def Material "Fiber" {{
    custom float prism:fiberCuticleTilt = 2
    token outputs:surface.connect = </Fiber/P.outputs:surface>
    def Shader "P" {{
        uniform token info:id = "UsdPreviewSurface"
        float inputs:roughness = 0.53
        color3f inputs:diffuseColor.connect = </Fiber/Color.outputs:result>
    }}
    def Shader "Color" {{
        uniform token info:id = "UsdPrimvarReader_float3"
        token inputs:varname = "displayColor"
        float3 outputs:result
    }}
}}

def Material "Undercoat" {{
    token outputs:surface.connect = </Undercoat/P.outputs:surface>
    def Shader "P" {{
        uniform token info:id = "UsdPreviewSurface"
        float inputs:roughness = 0.58
        color3f inputs:diffuseColor.connect = </Undercoat/Texture.outputs:rgb>
    }}
    def Shader "Texture" {{
        uniform token info:id = "UsdUVTexture"
        asset inputs:file = @FoxBase.png@
        token inputs:sourceColorSpace = "sRGB"
        float2 inputs:st.connect = </Undercoat/UV.outputs:result>
        float3 outputs:rgb
    }}
    def Shader "UV" {{
        uniform token info:id = "UsdPrimvarReader_float2"
        token inputs:varname = "st"
        float2 outputs:result
    }}
}}
''', encoding="ascii")
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--strands", type=int, default=2500)
    args = parser.parse_args()
    if args.strands < 1:
        parser.error("--strands must be positive")
    args.output.mkdir(parents=True, exist_ok=True)
    model, linear = load_fox(args.source, args.output)
    curves, colors = coat(model, linear, args.strands)
    print(write_stage(args.output, model, curves, colors))


if __name__ == "__main__":
    main()
