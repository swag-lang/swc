#!/usr/bin/env python3
"""Convert Morgan McGuire's Crytek Sponza (OBJ, MTL and PNG textures) to the GLB fixture of Prism.

The source is `sponza.zip` from McGuire's Computer Graphics Archive
(https://casual-effects.com/data), unzipped into one directory: `sponza.obj`, `sponza.mtl` and
`textures/`. The output is one self-contained GLB that `Prism.Scene.load` reads:

- Geometry. Each OBJ group becomes a node and a mesh, and each material used in the group one
  primitive of it, in the order of the file. Quads are split along their first diagonal. Each
  primitive keeps the distinct (position, texture coordinate, normal) triples of its faces, in
  order of first use, with 32-bit float positions, normals and texture coordinates, and 16-bit
  indices when it has fewer than 65536 vertices, 32-bit otherwise.
- Units and axes. The OBJ is in centimeters with +Y up: positions are multiplied by `--scale`
  (0.01, meters) and the axes are kept. Texture coordinates become (u, 1 - v), since glTF puts
  the origin of an image at its top left.
- Materials. Stone, ceramics, cloth, foliage and iron use distinct roughness values. Authored
  gloss and specular masks modulate roughness within the range of their material. Woven cloth
  uses KHR_materials_sheen and tints KHR_materials_diffuse_transmission with its base color map.
  The chains are iron. `map_Kd` becomes the base
  color texture, stored as JPEG. A material with `map_d` is `MASK` with a cutoff of 0.5 and
  double-sided (leaves and chains are single planes); its base color texture is an RGBA PNG whose
  alpha is the luminance of the `map_d` image. `map_bump` is a height map: it becomes a tangent
  space normal map, stored as PNG, from central differences of the heights (wrapping at the edges,
  since the textures tile) times `--bump-strength`, with +X along u and +Y up the image, as glTF
  expects. A material without `map_Kd` keeps its `Kd` as base color factor.
- With `--pbr-source`, Pestana's dedicated color, tangent normal, roughness and metalness maps
  supply all 24 textured surfaces. `--floor-tiles` supplies the four-meter Poly Haven paving
  set used in the checked-in benchmark. The fixture README names the source versions.
- Images. Base color images are scaled down to `--texture-size` texels on their longest side, and
  normal maps to `--normal-size`, with Lanczos filtering; smaller images keep their size. Every
  texture reads one sampler: trilinear filtering, repeat.
- Calibration. With `--pbr-source`, the converted materials are then calibrated (CALIBRATION
  below): the stone's base color is brightened and, for the orange vaults and arches,
  desaturated; an occlusion map derived from each masonry normal map goes in the red channel of
  its metallic-roughness texture and darkens its joints; the masonry normals are deepened; and
  the fabrics' sheen takes their own color. `--refine` applies only this step to a GLB converted
  without it, so the fixture can be calibrated without the original sources.
- Lighting and cameras. A directional sun through the roof opening and two warm point lights in
  the arcades use KHR_lights_punctual. Perspective cameras frame the atrium and upper gallery.
  Light intensities are authored for unit exposure with no environment illumination.

The output depends only on the source, the options and the numpy and Pillow versions (the JPEG
and PNG encoders).

    python3 tools/std/prism/convert-sponza.py --source DIR --output FILE.glb [--scale 0.01]
        [--texture-size 1024] [--normal-size 512] [--jpeg-quality 90] [--bump-strength 4]
    python3 tools/std/prism/convert-sponza.py --refine CONVERTED.glb --output FILE.glb [--jpeg-quality 90]
"""

import argparse
import io
import json
import math
import os
from pathlib import Path
import struct
import sys

import numpy
from PIL import Image

ARRAY_BUFFER = 34962
ELEMENT_ARRAY_BUFFER = 34963
FLOAT = 5126
UNSIGNED_SHORT = 5123
UNSIGNED_INT = 5125
LINEAR = 9729
LINEAR_MIPMAP_LINEAR = 9987
REPEAT = 10497

# These legacy masks describe highlights under Phong shading. Author the endpoints for each
# surface rather than treating specular intensity as glTF metalness or inverting it directly.
# The two roughnesses correspond to the dark and light ends of the source mask.
SURFACE_MASKS = {
    "floor": ("floor_gloss.png", 0.81, 0.33),
    "bricks": ("spnza_bricks_a_spec.png", 0.92, 0.68),
    "arch": ("sponza_arch_spec.png", 0.86, 0.53),
    "column_a": ("sponza_column_a_spec.png", 0.90, 0.55),
    "column_b": ("sponza_column_b_spec.png", 0.90, 0.55),
    "column_c": ("sponza_column_c_spec.png", 0.90, 0.55),
    "vase_round": ("vase_round_spec.png", 0.68, 0.34),
}


def parse_mtl(path):
    """Returns the materials of an MTL file, in file order, as dictionaries of their statements."""
    materials = []
    with open(path, encoding="latin-1") as source:
        for line in source:
            words = line.split()
            if not words or words[0].startswith("#"):
                continue
            if words[0] == "newmtl":
                materials.append({"name": words[1]})
            elif materials:
                materials[-1][words[0]] = " ".join(words[1:]).replace("\\", "/")
    return materials


def parse_obj(path):
    """Returns positions, texture coordinates, normals, and the triangles of each (group, material)
    as lists of (position, texcoord, normal) zero-based index triples, in order of first use."""
    positions, texcoords, normals = [], [], []
    groups = {}
    group, material = "default", None

    def resolve(index, count):
        value = int(index)
        return value - 1 if value > 0 else count + value

    with open(path, encoding="latin-1") as source:
        for line in source:
            words = line.split()
            if not words:
                continue
            kind = words[0]
            if kind == "v":
                positions.append([float(x) for x in words[1:4]])
            elif kind == "vt":
                texcoords.append([float(x) for x in words[1:3]])
            elif kind == "vn":
                normals.append([float(x) for x in words[1:4]])
            elif kind == "g":
                group = " ".join(words[1:]) or "default"
            elif kind == "usemtl":
                material = words[1]
            elif kind == "f":
                corners = []
                for word in words[1:]:
                    parts = word.split("/")
                    if len(parts) != 3 or not parts[1] or not parts[2]:
                        sys.exit(f"face corner `{word}` lacks a texture coordinate or a normal")
                    corners.append((resolve(parts[0], len(positions)),
                                    resolve(parts[1], len(texcoords)),
                                    resolve(parts[2], len(normals))))
                triangles = groups.setdefault(group, {}).setdefault(material, [])
                for i in range(1, len(corners) - 1):
                    triangles.append((corners[0], corners[i], corners[i + 1]))
    return (numpy.array(positions, numpy.float64), numpy.array(texcoords, numpy.float64),
            numpy.array(normals, numpy.float64), groups)


def fit(image, size):
    """Returns `image` scaled down so that its longest side is at most `size` texels."""
    longest = max(image.size)
    if longest <= size:
        return image
    width = max(1, round(image.width * size / longest))
    height = max(1, round(image.height * size / longest))
    return image.resize((width, height), Image.LANCZOS)


def encode(image, kind, quality):
    data = io.BytesIO()
    if kind == "image/jpeg":
        image.save(data, "JPEG", quality=quality, optimize=True, subsampling=2)
    else:
        image.save(data, "PNG", optimize=True)
    return data.getvalue()


def normal_map(height_path, size, strength):
    """Returns the tangent-space normal map of the height map at `height_path`."""
    heights = fit(Image.open(height_path).convert("L"), size)
    h = numpy.asarray(heights, numpy.float64) / 255.0
    # Rows run down the image: the slope up the image is the opposite of the row slope.
    du = (numpy.roll(h, -1, axis=1) - numpy.roll(h, 1, axis=1)) * 0.5 * strength
    dv = -(numpy.roll(h, -1, axis=0) - numpy.roll(h, 1, axis=0)) * 0.5 * strength
    n = numpy.stack([-du, -dv, numpy.ones_like(h)], axis=-1)
    n /= numpy.linalg.norm(n, axis=-1, keepdims=True)
    rgb = numpy.clip(numpy.rint((n * 0.5 + 0.5) * 255.0), 0, 255).astype(numpy.uint8)
    return Image.fromarray(rgb, "RGB")


class Writer:
    def __init__(self):
        self.binary = bytearray()
        self.texture_indices = {}
        self.document = {
            "asset": {"version": "2.0", "generator": "swag tools/std/prism/convert-sponza.py"},
            "scene": 0, "scenes": [{"name": "sponza", "nodes": []}], "nodes": [], "meshes": [],
            "materials": [], "textures": [], "samplers": [{
                "magFilter": LINEAR, "minFilter": LINEAR_MIPMAP_LINEAR, "wrapS": REPEAT,
                "wrapT": REPEAT}],
            "images": [], "accessors": [], "bufferViews": [], "buffers": []}

    def view(self, data, target=None):
        while len(self.binary) % 4:
            self.binary.append(0)
        view = {"buffer": 0, "byteOffset": len(self.binary), "byteLength": len(data)}
        if target is not None:
            view["target"] = target
        self.binary += data
        self.document["bufferViews"].append(view)
        return len(self.document["bufferViews"]) - 1

    def accessor(self, array, kind, target, bounds=False):
        view = self.view(array.tobytes(), target)
        accessor = {"bufferView": view, "componentType": {numpy.float32: FLOAT,
                    numpy.uint16: UNSIGNED_SHORT, numpy.uint32: UNSIGNED_INT}[array.dtype.type],
                    "count": len(array), "type": kind}
        if bounds:
            accessor["min"] = [float(x) for x in array.min(axis=0)]
            accessor["max"] = [float(x) for x in array.max(axis=0)]
        self.document["accessors"].append(accessor)
        return len(self.document["accessors"]) - 1

    def texture(self, data, mime, share=False):
        if share and data in self.texture_indices:
            return self.texture_indices[data]
        images = self.document["images"]
        images.append({"bufferView": self.view(data), "mimeType": mime})
        self.document["textures"].append({"sampler": 0, "source": len(images) - 1})
        index = len(self.document["textures"]) - 1
        if share:
            self.texture_indices[data] = index
        return index

    def finish(self):
        """Returns the document and its binary chunk, with the buffer that holds the chunk."""
        while len(self.binary) % 4:
            self.binary.append(0)
        self.document["buffers"].append({"byteLength": len(self.binary)})
        return self.document, self.binary


def pack(document, binary):
    """Returns the GLB file of `document` and its binary chunk."""
    text = json.dumps(document, separators=(",", ":")).encode()
    text += b" " * (-len(text) % 4)
    binary = bytes(binary) + b"\0" * (-len(binary) % 4)
    total = 12 + 8 + len(text) + 8 + len(binary)
    return (struct.pack("<III", 0x46546C67, 2, total) +
            struct.pack("<II", len(text), 0x4E4F534A) + text +
            struct.pack("<II", len(binary), 0x004E4942) + binary)


def unpack(path):
    """Returns the document and the binary chunk of the GLB file at `path`."""
    data = open(path, "rb").read()
    length = struct.unpack("<I", data[12:16])[0]
    document = json.loads(data[20:20 + length])
    start = 20 + length
    size = struct.unpack("<I", data[start:start + 4])[0]
    return document, bytearray(data[start + 8:start + 8 + size])


# Calibration of the PBR materials, judged under the solar sky in Swag Scope against a
# photographic reference of a sunlit stone courtyard:
#
# - `albedo` scales the linear base color. Pestana's stone averages 0.25 to 0.34, darker than
#   limestone; brighter stone returns more light into the arcades.
# - `saturation` scales the linear base color's distance from its luminance. The vaults and
#   arches were orange where limestone is cream.
# - `cavity` is the depth of the occlusion derived from the normal map: how much a texel that
#   lies below its surroundings, in the height integrated from the normals, loses of its ambient
#   light. The map goes in the red channel of the metallic-roughness texture, as glTF's
#   occlusion, multiplied into the floor's own occlusion. `cavityAlbedo` darkens the base color
#   by the same map, for the grime that collects in joints and pores.
# - `normal` scales the normal map, whose slopes are shallow on the floor and the masonry.
# - `sheen` tints the sheen of the woven fabrics by their own base color texture instead of a
#   gray, which veiled the dyed cloth, and `color` deepens their base color.
CALIBRATION = {
    "floor": {"cavity": 0.6, "normal": 3, "albedo": 1.35, "cavityAlbedo": 0.4},
    "bricks": {"cavity": 0.8, "normal": 2.5, "albedo": 1.45, "cavityAlbedo": 0.4, "saturation": 0.85},
    "arch": {"cavity": 0.8, "normal": 2.5, "albedo": 1.6, "cavityAlbedo": 0.4, "saturation": 0.8},
    "ceiling": {"cavity": 0.8, "normal": 2, "albedo": 1.15, "cavityAlbedo": 0.4, "saturation": 0.7},
    "column_a": {"cavity": 0.8, "normal": 1.5, "albedo": 1.35, "cavityAlbedo": 0.4, "saturation": 0.85},
    "column_b": {"cavity": 0.8, "normal": 1.5, "albedo": 1.5, "cavityAlbedo": 0.4, "saturation": 0.85},
    "column_c": {"cavity": 0.8, "normal": 1.5, "albedo": 1.25, "cavityAlbedo": 0.4},
    "details": {"cavity": 0.8, "normal": 1.5},
    "Material__298": {"cavity": 0.7},
    "Material__25": {"cavity": 0.7},
    "vase": {"cavity": 0.7},
    "vase_round": {"cavity": 0.7},
    "roof": {"cavity": 0.6},
    **{f"fabric_{letter}": {"sheen": 0.12, "color": 0.62} for letter in "acdefg"},
}
# Preserve the marker written before the tool moved.
CALIBRATED = "swag tools/prism-sponza.py, calibrated materials"
CAVITY_RADII = (2, 8, 24)


def height_from_normals(normal):
    """Integrates a tiling glTF tangent-space normal map into heights, in texels, by the
    Frankot-Chellappa projection onto integrable surfaces."""
    n = numpy.asarray(normal.convert("RGB"), numpy.float64) / 255 * 2 - 1
    nz = numpy.maximum(n[..., 2], 0.2)
    du = -n[..., 0] / nz
    # +Y points up the image, and rows run down it.
    dv = n[..., 1] / nz
    rows, columns = du.shape
    wu, wv = numpy.meshgrid(numpy.fft.fftfreq(columns) * 2 * math.pi,
                            numpy.fft.fftfreq(rows) * 2 * math.pi)
    denominator = wu ** 2 + wv ** 2
    denominator[0, 0] = 1
    spectrum = (-1j * wu * numpy.fft.fft2(du) - 1j * wv * numpy.fft.fft2(dv)) / denominator
    spectrum[0, 0] = 0
    return numpy.real(numpy.fft.ifft2(spectrum))


def blur(values, sigma):
    """Gaussian blur of a tiling map, by `sigma` texels."""
    rows, columns = values.shape
    fv = numpy.fft.fftfreq(rows)[:, None]
    fu = numpy.fft.fftfreq(columns)[None, :]
    kernel = numpy.exp(-2 * (math.pi * sigma) ** 2 * (fu ** 2 + fv ** 2))
    return numpy.real(numpy.fft.ifft2(numpy.fft.fft2(values) * kernel))


def cavity_map(normal, depth):
    """Returns the occlusion of each texel by its surroundings, from one (open) down to
    1 - depth, averaged over several radii. Each radius is normalized by its 99th percentile."""
    heights = height_from_normals(normal)
    result = numpy.ones_like(heights)
    for radius in CAVITY_RADII:
        below = numpy.maximum(blur(heights, radius) - heights, 0)
        scale = numpy.percentile(below, 99) + 1e-6
        result *= 1 - depth * numpy.clip(below / scale, 0, 1) / len(CAVITY_RADII)
    return result


def calibrate(document, binary, jpeg_quality):
    """Applies CALIBRATION to the converted PBR document and returns the new binary chunk,
    without the image data it replaces."""
    def image_of(info):
        index = document["textures"][info["index"]]["source"]
        view = document["bufferViews"][document["images"][index]["bufferView"]]
        start = view.get("byteOffset", 0)
        return index, Image.open(io.BytesIO(bytes(binary[start:start + view["byteLength"]])))

    replaced = {}

    def replace(index, image, mime):
        if index in replaced:
            sys.exit(f"image {index} is shared by two calibrated materials")
        data = encode(image, mime, jpeg_quality)
        while len(binary) % 4:
            binary.append(0)
        document["bufferViews"].append({"buffer": 0, "byteOffset": len(binary), "byteLength": len(data)})
        binary.extend(data)
        replaced[index] = {"bufferView": len(document["bufferViews"]) - 1, "mimeType": mime}

    for material in document["materials"]:
        settings = CALIBRATION.get(material["name"])
        if not settings:
            continue
        pbr = material["pbrMetallicRoughness"]
        if "normal" in settings:
            material["normalTexture"]["scale"] = settings["normal"]
        if "color" in settings:
            pbr["baseColorFactor"] = [settings["color"]] * 3 + [1.0]
        if "sheen" in settings:
            material["extensions"]["KHR_materials_sheen"].update(
                sheenColorFactor=[settings["sheen"]] * 3,
                sheenColorTexture={"index": pbr["baseColorTexture"]["index"]})

        occlusion = None
        if "cavity" in settings:
            _, normal = image_of(material["normalTexture"])
            index, packed = image_of(pbr["metallicRoughnessTexture"])
            occlusion = cavity_map(normal, settings["cavity"])
            channels = (numpy.repeat(numpy.asarray(packed)[..., None], 3, axis=2) if packed.mode == "L"
                        else numpy.asarray(packed.convert("RGB")).copy())
            if "occlusionTexture" in material:
                # The floor's packed texture already holds its own occlusion in red.
                occlusion = occlusion * channels[..., 0] / 255
            channels[..., 0] = numpy.clip(numpy.rint(occlusion * 255), 0, 255).astype(numpy.uint8)
            replace(index, Image.fromarray(channels, "RGB"), "image/png")
            material["occlusionTexture"] = {"index": pbr["metallicRoughnessTexture"]["index"]}

        if {"albedo", "saturation", "cavityAlbedo"} & settings.keys():
            index, color = image_of(pbr["baseColorTexture"])
            srgb = numpy.asarray(color.convert("RGB"), numpy.float64) / 255
            linear = numpy.where(srgb <= 0.04045, srgb / 12.92, ((srgb + 0.055) / 1.055) ** 2.4)
            linear = linear * settings.get("albedo", 1.0)
            if "saturation" in settings:
                luminance = (linear @ numpy.array([0.2126, 0.7152, 0.0722]))[..., None]
                linear = luminance + settings["saturation"] * (linear - luminance)
            if "cavityAlbedo" in settings:
                linear = linear * (1 - settings["cavityAlbedo"] * (1 - occlusion))[..., None]
            linear = numpy.clip(linear, 0, 0.85)
            srgb = numpy.where(linear <= 0.0031308, linear * 12.92, 1.055 * linear ** (1 / 2.4) - 0.055)
            rgb = Image.fromarray(numpy.clip(numpy.rint(srgb * 255), 0, 255).astype(numpy.uint8), "RGB")
            if color.mode == "RGBA":
                rgb.putalpha(color.getchannel("A"))
                replace(index, rgb, "image/png")
            else:
                replace(index, rgb, "image/jpeg")

    for index, image in replaced.items():
        document["images"][index] = image

    # Keep only the views that images and accessors still use, in their original order.
    used = {image["bufferView"] for image in document["images"]}
    used |= {accessor["bufferView"] for accessor in document["accessors"] if "bufferView" in accessor}
    kept, views, result = {}, [], bytearray()
    for index, view in enumerate(document["bufferViews"]):
        if index not in used:
            continue
        while len(result) % 4:
            result.append(0)
        start = view.get("byteOffset", 0)
        moved = dict(view, byteOffset=len(result))
        result.extend(binary[start:start + view["byteLength"]])
        kept[index] = len(views)
        views.append(moved)
    while len(result) % 4:
        result.append(0)
    document["bufferViews"] = views
    for item in document["images"] + document["accessors"]:
        if "bufferView" in item:
            item["bufferView"] = kept[item["bufferView"]]
    document["buffers"] = [{"byteLength": len(result)}]
    document["asset"]["generator"] = CALIBRATED
    return result


def add_lighting_and_cameras(document, scale):
    def orientation(yaw, pitch):
        # Apply the pitch, then the yaw, to the glTF camera and light forward axis (-Z).
        y = math.radians(yaw) / 2
        x = math.radians(pitch) / 2
        return [round(value, 9) for value in (math.cos(y) * math.sin(x),
                                               math.sin(y) * math.cos(x),
                                               -math.sin(y) * math.sin(x),
                                               math.cos(y) * math.cos(x))]

    def place(node):
        document["scenes"][0]["nodes"].append(len(document["nodes"]))
        document["nodes"].append(node)

    meters = scale / 0.01
    extension = "KHR_lights_punctual"
    lights = [
        {"name": "Courtyard sun", "type": "directional", "color": [1.0, 0.955, 0.89], "intensity": 4.5},
        {"name": "West arcade lamp", "type": "point", "color": [1.0, 0.66, 0.40],
         "intensity": 11 * meters ** 2, "range": 8 * meters},
        {"name": "East arcade lamp", "type": "point", "color": [1.0, 0.79, 0.57],
         "intensity": 12 * meters ** 2, "range": 7 * meters},
    ]
    document.setdefault("extensionsUsed", []).append(extension)
    document["extensions"] = {extension: {"lights": lights}}
    place({"name": lights[0]["name"], "rotation": orientation(-77, -72),
           "extensions": {extension: {"light": 0}}})
    for index, position in enumerate(((-7.3, 2.8, 2.9), (5.5, 2.9, -3.1)), start=1):
        place({"name": lights[index]["name"], "translation": [value * meters for value in position],
               "extensions": {extension: {"light": index}}})

    document["cameras"] = []
    for name, position, yaw, pitch, fov in (
        ("Atrium", (-11.6, 2.05, 0.25), -92, 6, 54),
        ("Upper gallery", (7.4, 6.6, 3.15), 61, -13, 51),
    ):
        index = len(document["cameras"])
        document["cameras"].append({"name": name, "type": "perspective",
                                    "perspective": {"yfov": math.radians(fov),
                                                    "znear": 0.05 * meters}})
        place({"name": name, "camera": index,
               "translation": [value * meters for value in position],
               "rotation": orientation(yaw, pitch)})


def woven_material(entry):
    transmission = {"diffuseTransmissionFactor": 0.5}
    color = entry["pbrMetallicRoughness"].get("baseColorTexture")
    if color:
        transmission["diffuseTransmissionColorTexture"] = color
    # The curtains have modeled front and back faces.
    entry.setdefault("extensions", {}).update({
        "KHR_materials_sheen": {"sheenColorFactor": [0.065, 0.055, 0.045],
                                "sheenRoughnessFactor": 0.74},
        "KHR_materials_diffuse_transmission": transmission})


def pbr_material(out, original, authored, maps, options):
    """Pack Pestana's material channels and retain the original coverage masks and UVs."""
    name = original["name"]
    maps_lower = {key.lower(): value for key, value in authored.items()}

    def read_map(slot, mode, size):
        filename = Path(maps_lower[slot]).name.lower()
        return fit(Image.open(maps[filename]).convert(mode), size)

    def texture(image, mime="image/png"):
        return {"index": out.texture(encode(image, mime, options.jpeg_quality), mime, share=True)}

    entry = {"name": name}
    pbr = entry["pbrMetallicRoughness"] = {}
    if name == "floor" and options.floor_tiles:
        # The four-meter material repeat matches the floor's existing UVs.
        def tiles(channel, size):
            file = Path(options.floor_tiles) / f"floor_tiles_02_{channel}_1k.png"
            return fit(Image.open(file).convert("RGB"), size)

        color = tiles("diff", options.texture_size)
        normal = tiles("nor_gl", options.normal_size)
        packed = tiles("arm", options.normal_size)
        pbr["metallicFactor"] = 0.0
        entry["occlusionTexture"] = pbr["metallicRoughnessTexture"] = texture(packed)
    else:
        color = read_map("map_kd", "RGB", options.texture_size)
        normal = read_map("map_bump", "RGB", options.normal_size)
        # Pestana authored DirectX tangent normals. glTF uses +Y, as does the paving map.
        red, green, blue = normal.split()
        normal = Image.merge("RGB", (red, green.point(lambda value: 255 - value), blue))
        rough = read_map("map_ns", "L", options.normal_size)
        metal = read_map("map_ka", "L", options.normal_size)
        if name == "details":
            # The pack contains the metal inlay mask, although its MTL names the black swatch.
            metal = fit(Image.open(maps["sponza_details_metallic.tga"]).convert("L"), options.normal_size)
        if metal.size != rough.size:
            metal = metal.resize(rough.size, Image.Resampling.BILINEAR)
        # The MTL repeats one gray factor on every mapped surface. The color map already
        # supplies the reflectance; multiplying all of the stone by gray absorbs its bounce.
        if name.startswith("fabric_"):
            pbr["baseColorFactor"] = [0.76, 0.76, 0.76, 1.0]
        elif name == "Material__57":
            pbr["baseColorFactor"] = [0.55, 0.46, 0.55, 1.0]
        if metal.getextrema() == (0, 0):
            pbr["metallicFactor"] = 0.0
            pbr["metallicRoughnessTexture"] = texture(rough)
        else:
            pbr["metallicRoughnessTexture"] = texture(Image.merge("RGB", (Image.new("L", rough.size, 255), rough, metal)))

    entry["normalTexture"] = texture(normal)
    if "map_d" in original:
        mask = Image.open(Path(options.source) / original["map_d"]).convert("L")
        color.putalpha(mask.resize(color.size, Image.Resampling.LANCZOS))
        pbr["baseColorTexture"] = texture(color)
        entry.update(alphaMode="MASK", alphaCutoff=0.5, doubleSided=True)
    else:
        pbr["baseColorTexture"] = texture(color, "image/jpeg")
    return entry


def convert(options):
    source = options.source
    materials = parse_mtl(os.path.join(source, "sponza.mtl"))
    positions, texcoords, normals, groups = parse_obj(os.path.join(source, "sponza.obj"))
    out = Writer()

    authored = {}
    if options.pbr_source:
        directory = Path(options.pbr_source)
        credits = "Crytek Sponza by Frank Meinl (Crytek), adapted by Morgan McGuire. PBR materials by Alexandre Pestana."
        if options.floor_tiles:
            credits += " Floor Tiles 02 by Rob Tuytel (Poly Haven, CC0)."
        out.document["asset"]["copyright"] = credits
        authored = {m["name"]: m for m in parse_mtl(directory / "sponzaPBR.mtl")}
        maps = {file.name.lower(): file for file in (directory / "textures_pbr").iterdir()}

    material_index = {}
    for material in materials:
        name = material["name"]
        if name in authored:
            material_index[name] = len(out.document["materials"])
            out.document["materials"].append(pbr_material(out, material, authored[name], maps, options))
            continue
        roughness = {"chain": 0.57, "flagpole": 0.54, "leaf": 0.64, "Material__57": 0.61,
                     "vase": 0.67, "vase_hanging": 0.48}.get(name, 0.84)
        entry = {"name": name, "pbrMetallicRoughness": {
            "metallicFactor": 1.0 if name == "chain" else 0.0, "roughnessFactor": roughness}}
        pbr = entry["pbrMetallicRoughness"]
        if name in SURFACE_MASKS:
            path, dry, polished = SURFACE_MASKS[name]
            mask = fit(Image.open(os.path.join(source, "textures", path)).convert("L"),
                       options.normal_size)
            rough = mask.point([round(255 * dry + value * (polished - dry)) for value in range(256)])
            # A grayscale PNG reads the same value in G. The metalness factor masks its B channel.
            pbr["metallicRoughnessTexture"] = {"index": out.texture(encode(rough, "image/png", 0), "image/png")}
            pbr["roughnessFactor"] = 1.0
        if name.startswith("fabric_"):
            pbr["baseColorFactor"] = [0.76, 0.76, 0.76, 1.0]
        if name == "Material__57":
            # The potted foliage texture was authored for the legacy scene's unscaled diffuse light.
            pbr["baseColorFactor"] = [0.55, 0.46, 0.55, 1.0]
        diffuse = material.get("map_Kd")
        mask = material.get("map_d")
        if diffuse:
            color = fit(Image.open(os.path.join(source, diffuse)).convert("RGB"),
                        options.texture_size)
            if mask:
                alpha = Image.open(os.path.join(source, mask)).convert("L").resize(color.size,
                                                                                   Image.LANCZOS)
                color.putalpha(alpha)
                pbr["baseColorTexture"] = {"index": out.texture(encode(color, "image/png", 0),
                                                                "image/png")}
            else:
                pbr["baseColorTexture"] = {"index": out.texture(
                    encode(color, "image/jpeg", options.jpeg_quality), "image/jpeg")}
        else:
            kd = [float(x) for x in material.get("Kd", "1 1 1").split()]
            pbr["baseColorFactor"] = kd + [1.0]
        if mask:
            entry["alphaMode"] = "MASK"
            entry["alphaCutoff"] = 0.5
            entry["doubleSided"] = True
        height_map = "textures/sponza_arch_bump.png" if name == "arch" else material.get("map_bump")
        if height_map:
            bump = normal_map(os.path.join(source, height_map), options.normal_size,
                              options.bump_strength)
            entry["normalTexture"] = {"index": out.texture(encode(bump, "image/png", 0),
                                                           "image/png")}
        material_index[material["name"]] = len(out.document["materials"])
        out.document["materials"].append(entry)

    for entry in out.document["materials"]:
        if entry["name"].startswith("fabric_"):
            woven_material(entry)
            used = out.document.setdefault("extensionsUsed", [])
            for extension in entry["extensions"]:
                if extension not in used:
                    used.append(extension)

    for group, by_material in groups.items():
        primitives = []
        for material, triangles in by_material.items():
            corners = numpy.array(triangles, numpy.int64).reshape(-1, 3)
            unique, first, inverse = numpy.unique(corners, axis=0, return_index=True,
                                                  return_inverse=True)
            # Number the vertices in order of first use, not in sorted order.
            order = numpy.argsort(first, kind="stable")
            rank = numpy.empty_like(order)
            rank[order] = numpy.arange(len(order))
            unique = unique[order]
            indices = rank[inverse.reshape(-1)]
            p = (positions[unique[:, 0]] * options.scale).astype(numpy.float32)
            t = texcoords[unique[:, 1]].copy()
            t[:, 1] = 1.0 - t[:, 1]
            n = normals[unique[:, 2]]
            n /= numpy.maximum(numpy.linalg.norm(n, axis=1, keepdims=True), 1e-12)
            index_type = numpy.uint16 if len(unique) < 65536 else numpy.uint32
            primitive = {"attributes": {
                "POSITION": out.accessor(p, "VEC3", ARRAY_BUFFER, True),
                "NORMAL": out.accessor(n.astype(numpy.float32), "VEC3", ARRAY_BUFFER),
                "TEXCOORD_0": out.accessor(t.astype(numpy.float32), "VEC2", ARRAY_BUFFER)},
                "indices": out.accessor(indices.astype(index_type), "SCALAR",
                                        ELEMENT_ARRAY_BUFFER)}
            if material is not None:
                primitive["material"] = material_index[material]
            primitives.append(primitive)
        out.document["meshes"].append({"name": group, "primitives": primitives})
        out.document["nodes"].append({"name": group, "mesh": len(out.document["meshes"]) - 1})
        out.document["scenes"][0]["nodes"].append(len(out.document["nodes"]) - 1)

    add_lighting_and_cameras(out.document, options.scale)
    document, binary = out.finish()
    if options.pbr_source:
        binary = calibrate(document, binary, options.jpeg_quality)

    with open(options.output, "wb") as target:
        target.write(pack(document, binary))


def refine(options):
    """Calibrates the materials of a GLB converted with --pbr-source before calibration existed."""
    document, binary = unpack(options.refine)
    if "Pestana" not in document["asset"].get("copyright", ""):
        sys.exit(f"{options.refine}: not converted with --pbr-source")
    if document["asset"].get("generator") == CALIBRATED:
        sys.exit(f"{options.refine}: the materials are already calibrated")
    binary = calibrate(document, binary, options.jpeg_quality)
    with open(options.output, "wb") as target:
        target.write(pack(document, binary))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--source", help="the unzipped sponza.zip")
    parser.add_argument("--refine", help="a GLB converted with --pbr-source, to calibrate without its sources")
    parser.add_argument("--pbr-source", help="Pestana's directory containing sponzaPBR.mtl and textures_pbr")
    parser.add_argument("--floor-tiles", help="directory with the three Poly Haven Floor Tiles 02 1k PNG maps")
    parser.add_argument("--output", required=True, help="the GLB file to write")
    parser.add_argument("--scale", type=float, default=0.01, help="meters per OBJ unit")
    parser.add_argument("--texture-size", type=int, default=1024)
    parser.add_argument("--normal-size", type=int, default=512)
    parser.add_argument("--jpeg-quality", type=int, default=90)
    parser.add_argument("--bump-strength", type=float, default=4.0)
    options = parser.parse_args()
    if options.refine:
        if options.source or options.pbr_source or options.floor_tiles:
            parser.error("--refine reads only the GLB it calibrates")
        refine(options)
        return
    if not options.source:
        parser.error("--source is required")
    if options.floor_tiles and not options.pbr_source:
        parser.error("--floor-tiles requires --pbr-source")
    convert(options)


if __name__ == "__main__":
    main()
