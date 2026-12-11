"""Render the path-traced ground truth of the global-illumination fixtures with Mitsuba 3.

Usage: python gireference.py <jobs.json>

run.py writes the jobs file and starts this script with the interpreter given to `--python`, which must hold the
pinned `mitsuba` wheel. The jobs file names the glTF scene, the renderer settings of the manifest's `gi.renderer`
entry, the image size, the samples per pixel and one entry per (rig, camera) pair with the files to write. The script
prints `engine <name> <version> <variant>`, then one line per job: `ok <id> <seconds>` or `error <id> <message>`.

The glTF scene is converted as Prism reads it: the meshes of the default scene under their node transforms, with
their normals and first texture coordinates; the metallic-roughness material with its base color,
metallic-roughness and normal textures and factors, evaluated by a BSDF that implements the formulas of Prism's
`shadeLight` (Lambert diffuse and height-correlated GGX, mixed by Schlick Fresnel); masked alpha as a Mitsuba
`mask`; back faces shaded with the reversed normal frame, as Prism shades a double-sided material. Emission is
read but Sponza has none.

Each job renders two linear radiance images, multiplied by the rig's exposure, as the PFM files
`<prefix>.full.pfm` and `<prefix>.direct.pfm`:
- `full`: every emitter of the rig and `maxDepth` path vertices, the ground truth;
- `direct`: only the punctual emitters (sun and point lights) and one bounce, the light Prism computes analytically
  with its shadow maps. The difference between them is the light a real-time global illumination must supply.
The samples are taken in passes; the means of the even and of the odd passes, two independent estimates whose
difference measures the noise, are written beside them as `<prefix>.<kind>.even.pfm` and `<prefix>.<kind>.odd.pfm`.

The pure-numpy parts, which read and transform the glTF scene, are imported by the tests without Mitsuba.
"""

import json
import math
from pathlib import Path
import sys
import time
import urllib.parse

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
import benchimage  # noqa: E402


# --- glTF -----------------------------------------------------------------------------------------------------------

COMPONENT_TYPES = {5120: np.int8, 5121: np.uint8, 5122: np.int16, 5123: np.uint16, 5125: np.uint32, 5126: np.float32}
COMPONENT_COUNTS = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
NORMALIZATION = {5120: 127.0, 5121: 255.0, 5122: 32767.0, 5123: 65535.0}


def gltf_document(path):
    """Returns the JSON of a glTF or GLB file, with `binary` holding the GLB's binary chunk if it has one."""
    data = path.read_bytes()
    if data[:4] != b"glTF":
        return json.loads(data)
    length, kind = np.frombuffer(data, "<u4", 2, 12)
    if kind != 0x4E4F534A:
        raise ValueError(f"{path}: the first GLB chunk is not JSON")
    document = json.loads(data[20:20 + length])
    if len(data) >= 28 + length:
        binary_length = int(np.frombuffer(data, "<u4", 1, 20 + length)[0])
        document["binary"] = data[28 + length:28 + length + binary_length]
    return document


def accessor_array(document, folder, index, buffers=None):
    """Reads an accessor that is neither sparse nor compressed, as an array of shape (count, components).

    Normalized integers become floats in [0, 1] or [-1, 1]; other integers keep their type.
    """
    accessor = document["accessors"][index]
    if "sparse" in accessor or "bufferView" not in accessor:
        raise ValueError(f"accessor {index} is sparse or has no buffer view")
    view = document["bufferViews"][accessor["bufferView"]]
    if "extensions" in view:
        raise ValueError(f"accessor {index} is compressed")
    buffers = {} if buffers is None else buffers
    if view["buffer"] not in buffers:
        buffer = document["buffers"][view["buffer"]]
        buffers[view["buffer"]] = (document["binary"] if "uri" not in buffer
                                   else (folder / urllib.parse.unquote(buffer["uri"])).read_bytes())
    data = buffers[view["buffer"]]
    dtype = np.dtype(COMPONENT_TYPES[accessor["componentType"]]).newbyteorder("<")
    components = COMPONENT_COUNTS[accessor["type"]]
    stride = view.get("byteStride", dtype.itemsize * components)
    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    count = accessor["count"]
    raw = np.frombuffer(data, np.uint8, (count - 1) * stride + dtype.itemsize * components if count else 0, start)
    values = np.lib.stride_tricks.as_strided(raw, (count, dtype.itemsize * components), (stride, 1))
    values = np.ascontiguousarray(values).view(dtype).reshape(count, components)
    if accessor.get("normalized") and accessor["componentType"] in NORMALIZATION:
        values = np.maximum(values / NORMALIZATION[accessor["componentType"]], -1.0)
    return values


def node_matrix(node):
    """Returns the local transform of a glTF node, for column vectors."""
    if "matrix" in node:
        return np.array(node["matrix"], dtype=np.float64).reshape(4, 4).T
    x, y, z, w = node.get("rotation", [0, 0, 0, 1])
    rotation = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                         [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                         [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
    matrix = np.eye(4)
    matrix[:3, :3] = rotation * np.array(node.get("scale", [1, 1, 1]))
    matrix[:3, 3] = node.get("translation", [0, 0, 0])
    return matrix


def mesh_nodes(document):
    """Yields (mesh index, world matrix) for every node of the default scene that places a mesh."""
    nodes = document.get("nodes", [])
    scenes = document.get("scenes", [])
    if scenes:
        roots = scenes[document.get("scene", 0)].get("nodes", [])
    else:
        children = {child for node in nodes for child in node.get("children", [])}
        roots = [index for index in range(len(nodes)) if index not in children]
    pending = [(root, np.eye(4)) for root in reversed(roots)]
    while pending:
        index, parent = pending.pop()
        node = nodes[index]
        world = parent @ node_matrix(node)
        pending.extend((child, world) for child in reversed(node.get("children", [])))
        if "mesh" in node:
            yield node["mesh"], world


def normalized_rows(values):
    lengths = np.linalg.norm(values, axis=1, keepdims=True)
    return np.where(lengths > 0, values / np.maximum(lengths, 1e-30), values)


def world_primitives(document, folder):
    """Returns the triangle primitives of the default scene in world space.

    Each is a dict of float64 arrays `positions`, `normals` (unit, through the inverse transpose), `texcoords` (the
    first set, or zeros), uint32 `indices` of shape (triangles, 3) wound counter-clockwise in world space, and the `material`
    index (None for the default material). A node that mirrors its geometry has its winding reversed, as Prism does.
    """
    buffers, primitives = {}, []
    for mesh, world in mesh_nodes(document):
        linear = world[:3, :3]
        normal_matrix = np.linalg.inv(linear).T
        mirrored = np.linalg.det(linear) < 0
        for primitive in document["meshes"][mesh]["primitives"]:
            if primitive.get("mode", 4) != 4:
                continue
            attributes = primitive["attributes"]
            positions = accessor_array(document, folder, attributes["POSITION"], buffers).astype(np.float64)
            count = len(positions)
            if "indices" in primitive:
                indices = accessor_array(document, folder, primitive["indices"], buffers).astype(np.uint32).reshape(-1, 3)
            else:
                indices = np.arange(count - count % 3, dtype=np.uint32).reshape(-1, 3)
            if mirrored:
                indices = indices[:, ::-1].copy()
            positions = positions @ linear.T + world[:3, 3]
            if "NORMAL" in attributes:
                normals = accessor_array(document, folder, attributes["NORMAL"], buffers).astype(np.float64)
                normals = normalized_rows(normals @ normal_matrix.T)
            else:
                normals = vertex_normals(positions, indices)
            if "TEXCOORD_0" in attributes:
                texcoords = accessor_array(document, folder, attributes["TEXCOORD_0"], buffers).astype(np.float64)
            else:
                texcoords = np.zeros((count, 2))
            primitives.append({"positions": positions, "normals": normals, "texcoords": texcoords,
                               "indices": indices,
                               "material": primitive.get("material")})
    return primitives


def vertex_normals(positions, indices):
    """Gives each vertex the area-weighted sum of the face normals around it, as Prism does without normals."""
    corners = positions[indices]
    faces = np.cross(corners[:, 1] - corners[:, 0], corners[:, 2] - corners[:, 0])
    normals = np.zeros_like(positions)
    for corner in range(3):
        np.add.at(normals, indices[:, corner], faces)
    return normalized_rows(normals)


def material_spec(document, index):
    """Returns what the reference reads of a glTF material, with the defaults of the specification.

    Texture entries hold the image index; `None` means no texture.
    """
    material = {} if index is None else document["materials"][index]
    pbr = material.get("pbrMetallicRoughness", {})

    def image(info):
        if info is None:
            return None
        texture = document["textures"][info["index"]]
        if info.get("texCoord", 0) != 0:
            raise ValueError(f"material {index}: only the first texture coordinate set is supported")
        return texture["source"]

    return {"baseColorFactor": list(pbr.get("baseColorFactor", [1, 1, 1, 1])),
            "baseColorTexture": image(pbr.get("baseColorTexture")),
            "metallicFactor": float(pbr.get("metallicFactor", 1)),
            "roughnessFactor": float(pbr.get("roughnessFactor", 1)),
            "metallicRoughnessTexture": image(pbr.get("metallicRoughnessTexture")),
            "normalTexture": image(material.get("normalTexture")),
            "normalScale": float(material.get("normalTexture", {}).get("scale", 1)),
            "emissiveFactor": list(material.get("emissiveFactor", [0, 0, 0])),
            "emissiveStrength": float(material.get("extensions", {}).get("KHR_materials_emissive_strength", {})
                                      .get("emissiveStrength", 1)),
            "emissiveTexture": image(material.get("emissiveTexture")),
            "alphaMode": material.get("alphaMode", "OPAQUE"),
            "alphaCutoff": float(material.get("alphaCutoff", 0.5)),
            "doubleSided": bool(material.get("doubleSided", False))}


def mask_opacity(alpha, factor, cutoff):
    """Returns the opacity of a masked material, one where `alpha * factor` reaches `cutoff` and zero elsewhere."""
    return (np.asarray(alpha, np.float64) * factor >= cutoff).astype(np.float32)


# --- Mitsuba ------------------------------------------------------------------------------------------------------
#
# Everything below imports Mitsuba, which only the interpreter given to `run.py --python` holds.


def register_gltf_bsdf(mi, dr):
    """Registers `gltf_pbr`, the glTF metallic-roughness BSDF with the formulas of Prism's `shadeLight`."""

    class GltfPbr(mi.BSDF):
        def __init__(self, props):
            mi.BSDF.__init__(self, props)
            self.base_factor = mi.Color3f(*[props.get(f"base_color_factor_{c}", 1.0) for c in "rgb"])
            self.metallic_factor = mi.Float(props.get("metallic_factor", 1.0))
            self.roughness_factor = mi.Float(props.get("roughness_factor", 1.0))
            self.normal_scale = mi.Float(props.get("normal_scale", 1.0))
            self.base_texture = props.get("base_color") if props.has_property("base_color") else None
            self.mr_texture = props.get("metallic_roughness") if props.has_property("metallic_roughness") else None
            self.normal_texture = props.get("normal") if props.has_property("normal") else None
            flags = (mi.BSDFFlags.DiffuseReflection | mi.BSDFFlags.GlossyReflection | mi.BSDFFlags.FrontSide
                     | mi.BSDFFlags.BackSide)
            self.m_components = [flags]
            self.m_flags = flags

        def inputs(self, si, active):
            """Returns the base color, the metallic factor, the GGX alpha and the shading frame at `si`.

            The frame is expressed in the local coordinates of `si.sh_frame` and is that of the normal-mapped normal
            of the front face; `back` tells whether `si.wi` comes from behind the geometric surface.
            """
            base = self.base_factor
            if self.base_texture is not None:
                base = base * self.base_texture.eval(si, active)
            metallic, roughness = self.metallic_factor, self.roughness_factor
            if self.mr_texture is not None:
                texel = self.mr_texture.eval(si, active)
                roughness, metallic = roughness * texel.y, metallic * texel.z
            metallic = dr.clip(metallic, 0.0, 1.0)
            roughness = dr.clip(roughness, 0.0, 1.0)
            alpha = roughness * roughness

            normal = mi.Vector3f(0, 0, 1)
            if self.normal_texture is not None:
                # The tangent follows increasing U and the bitangent decreasing V, the up direction of the image.
                tangent = si.sh_frame.to_local(si.dp_du)
                tangent = dr.normalize(mi.Vector3f(tangent.x, tangent.y, 0))
                bitangent = mi.Vector3f(-tangent.y, tangent.x, 0)
                bitangent = bitangent * dr.select(dr.dot(bitangent, si.sh_frame.to_local(si.dp_dv)) > 0, -1.0, 1.0)
                usable = dr.isfinite(tangent.x) & (dr.squared_norm(si.dp_du) > 0)
                texel = self.normal_texture.eval(si, active) * 2 - 1
                tilted = dr.normalize(tangent * (texel.x * self.normal_scale) + bitangent * (texel.y * self.normal_scale)
                                      + mi.Vector3f(0, 0, 1) * texel.z)
                normal = dr.select(usable, tilted, normal)
            back = dr.dot(si.n, si.to_world(si.wi)) < 0
            return base, metallic, alpha, mi.Frame3f(normal), back

        def value(self, base, metallic, alpha, wi, wo):
            """Returns the BSDF times the cosine of `wo`, both directions in the frame of the shading normal."""
            nl = dr.clip(wo.z, 0.0, 1.0)
            nv = dr.clip(wi.z, 0.0, 1.0)
            h = dr.normalize(wi + wo)
            nh = dr.clip(h.z, 0.0, 1.0)
            vh = dr.clip(dr.dot(wi, h), 0.0, 1.0)
            a2 = alpha * alpha
            f = nh * nh * (a2 - 1) + 1
            distribution = a2 / (dr.pi * f * f)
            ggx_v = nl * dr.sqrt(nv * nv * (1 - a2) + a2)
            ggx_l = nv * dr.sqrt(nl * nl * (1 - a2) + a2)
            visibility = dr.select(ggx_v + ggx_l > 0, 0.5 / (ggx_v + ggx_l), 0.0)
            schlick = dr.power(dr.clip(1 - vh, 0.0, 1.0), 5)
            dielectric_fresnel = 0.04 + (1 - 0.04) * schlick
            metal_fresnel = base + (1 - base) * schlick
            specular = nl * visibility * distribution
            diffuse = nl * base / dr.pi
            dielectric = diffuse + (specular - diffuse) * dielectric_fresnel
            metal = metal_fresnel * specular
            result = dielectric + (metal - dielectric) * metallic
            return dr.select(nl > 0, result, 0.0)

        def specular_probability(self, metallic):
            return 0.3 + 0.7 * metallic

        def local_pdf(self, metallic, alpha, wi, wo):
            distribution = mi.MicrofacetDistribution(mi.MicrofacetType.GGX, dr.maximum(alpha, 1e-4), True)
            h = dr.normalize(wi + wo)
            specular = distribution.pdf(wi, h) / dr.maximum(4 * dr.abs(dr.dot(wo, h)), 1e-12)
            diffuse = mi.warp.square_to_cosine_hemisphere_pdf(wo)
            chance = self.specular_probability(metallic)
            pdf = chance * specular + (1 - chance) * diffuse
            return dr.select((wo.z > 0) & (wi.z > 0), pdf, 0.0)

        def oriented(self, si, back, local):
            """Turns a direction of the front-face frame into `si.sh_frame` coordinates, reversed for a back face."""
            return dr.select(back, -local, local)

        def sample(self, ctx, si, sample1, sample2, active):
            base, metallic, alpha, frame, back = self.inputs(si, active)
            wi = frame.to_local(self.oriented(si, back, si.wi))
            chance = self.specular_probability(metallic)
            distribution = mi.MicrofacetDistribution(mi.MicrofacetType.GGX, dr.maximum(alpha, 1e-4), True)
            half, _ = distribution.sample(wi, sample2)
            reflected = mi.reflect(wi, half)
            diffuse = mi.warp.square_to_cosine_hemisphere(sample2)
            glossy = sample1 < chance
            wo = dr.select(glossy, reflected, diffuse)
            pdf = self.local_pdf(metallic, alpha, wi, wo)
            value = self.value(base, metallic, alpha, wi, wo)
            bs = dr.zeros(mi.BSDFSample3f)
            bs.wo = self.oriented(si, back, frame.to_world(wo))
            bs.pdf = pdf
            bs.eta = 1.0
            bs.sampled_type = dr.select(glossy, mi.UInt32(+mi.BSDFFlags.GlossyReflection),
                                        mi.UInt32(+mi.BSDFFlags.DiffuseReflection))
            bs.sampled_component = 0
            # A tilted normal can send a direction under the geometric surface; it carries no light.
            world = si.to_world(bs.wo)
            above = dr.dot(world, si.n) * dr.dot(si.to_world(si.wi), si.n) > 0
            valid = active & (pdf > 0) & above
            return bs, dr.select(valid, value / dr.maximum(pdf, 1e-30), 0.0)

        def eval(self, ctx, si, wo, active):
            base, metallic, alpha, frame, back = self.inputs(si, active)
            wi = frame.to_local(self.oriented(si, back, si.wi))
            local = frame.to_local(self.oriented(si, back, wo))
            return dr.select(active, self.value(base, metallic, alpha, wi, local), 0.0)

        def pdf(self, ctx, si, wo, active):
            _, metallic, alpha, frame, back = self.inputs(si, active)
            wi = frame.to_local(self.oriented(si, back, si.wi))
            local = frame.to_local(self.oriented(si, back, wo))
            return dr.select(active, self.local_pdf(metallic, alpha, wi, local), 0.0)

        def eval_pdf(self, ctx, si, wo, active):
            base, metallic, alpha, frame, back = self.inputs(si, active)
            wi = frame.to_local(self.oriented(si, back, si.wi))
            local = frame.to_local(self.oriented(si, back, wo))
            return (dr.select(active, self.value(base, metallic, alpha, wi, local), 0.0),
                    dr.select(active, self.local_pdf(metallic, alpha, wi, local), 0.0))

        def eval_null_transmission(self, si, active):
            return mi.Spectrum(0.0)

        def traverse(self, callback):
            pass

        def parameters_changed(self, keys):
            pass

        def to_string(self):
            return "GltfPbr[]"

    mi.register_bsdf("gltf_pbr", lambda props: GltfPbr(props))


class SceneConverter:
    """Converts a glTF scene into Mitsuba shapes once, so that every rig and camera reuses them."""

    def __init__(self, mi, dr, entry):
        self.mi, self.dr = mi, dr
        self.entry = entry
        self.document = gltf_document(entry)
        self.textures = {}
        self.bsdfs = {}
        self.shapes = []
        for number, primitive in enumerate(world_primitives(self.document, entry.parent)):
            self.shapes.append(self.mesh(f"primitive{number}", primitive))

    def image_path(self, image):
        source = self.document["images"][image]
        if "uri" not in source:
            raise ValueError(f"image {image} is not an external file")
        return self.entry.parent / urllib.parse.unquote(source["uri"])

    def pixels(self, image):
        """Returns the 8-bit pixels of an image as an array (height, width, channels) of floats in [0, 1]."""
        bitmap = self.mi.Bitmap(str(self.image_path(image)))
        values = np.array(bitmap, copy=False)
        if values.ndim == 2:
            values = values[:, :, None]
        scale = 65535.0 if values.dtype == np.uint16 else 255.0
        return values.astype(np.float32) / np.float32(scale)

    def texture(self, image, role):
        """Returns a bilinear, repeating texture of linear values; color images are decoded from sRGB."""
        key = (image, role)
        if key not in self.textures:
            values = self.pixels(image)
            if role == "opacity":
                raise ValueError("opacity textures are built by `bsdf`")
            channels = values[:, :, :3] if values.shape[2] >= 3 else np.repeat(values[:, :, :1], 3, axis=2)
            if role in ("color", "emissive"):
                channels = benchimage.srgb_to_linear(channels).astype(np.float32)
            self.textures[key] = self.mi.load_dict({"type": "bitmap", "bitmap": self.mi.Bitmap(np.ascontiguousarray(channels)),
                                                    "raw": True, "filter_type": "bilinear", "wrap_mode": "repeat"})
        return self.textures[key]

    def bsdf(self, index):
        if index in self.bsdfs:
            return self.bsdfs[index]
        spec = material_spec(self.document, index)
        factor = spec["baseColorFactor"]
        description = {"type": "gltf_pbr", "base_color_factor_r": factor[0], "base_color_factor_g": factor[1],
                       "base_color_factor_b": factor[2], "metallic_factor": spec["metallicFactor"],
                       "roughness_factor": spec["roughnessFactor"], "normal_scale": spec["normalScale"]}
        if spec["baseColorTexture"] is not None:
            description["base_color"] = self.texture(spec["baseColorTexture"], "color")
        if spec["metallicRoughnessTexture"] is not None:
            description["metallic_roughness"] = self.texture(spec["metallicRoughnessTexture"], "data")
        if spec["normalTexture"] is not None:
            description["normal"] = self.texture(spec["normalTexture"], "data")
        bsdf = self.mi.load_dict(description)
        if spec["alphaMode"] == "MASK":
            if spec["baseColorTexture"] is None:
                opacity = mask_opacity(np.ones((1, 1)), factor[3], spec["alphaCutoff"])
            else:
                values = self.pixels(spec["baseColorTexture"])
                alpha = values[:, :, 3] if values.shape[2] in (2, 4) else np.ones(values.shape[:2], np.float32)
                opacity = mask_opacity(alpha, factor[3], spec["alphaCutoff"])
            texture = {"type": "bitmap", "bitmap": self.mi.Bitmap(np.ascontiguousarray(opacity[:, :, None])),
                       "raw": True, "filter_type": "bilinear", "wrap_mode": "repeat"}
            bsdf = self.mi.load_dict({"type": "mask", "opacity": texture, "bsdf": bsdf})
        self.bsdfs[index] = bsdf
        return bsdf

    def emission(self, index):
        """Returns the area emitter of a material, or None when it emits nothing."""
        spec = material_spec(self.document, index)
        radiance = np.array(spec["emissiveFactor"], np.float64) * spec["emissiveStrength"]
        if not radiance.any():
            return None
        if spec["emissiveTexture"] is not None:
            raise ValueError(f"material {index}: textured emission is not converted yet")
        return self.mi.load_dict({"type": "area", "radiance": {"type": "rgb", "value": radiance.tolist()}})

    def mesh(self, name, primitive):
        mi = self.mi
        props = mi.Properties()
        props["bsdf"] = self.bsdf(primitive["material"])
        emitter = self.emission(primitive["material"])
        if emitter is not None:
            props["emitter"] = emitter
        positions, indices = primitive["positions"], primitive["indices"]
        mesh = mi.Mesh(name, len(positions), len(indices), props, has_vertex_normals=True, has_vertex_texcoords=True)
        params = mi.traverse(mesh)
        params["vertex_positions"] = mi.Float(positions.astype(np.float32).ravel())
        params["vertex_normals"] = mi.Float(primitive["normals"].astype(np.float32).ravel())
        params["vertex_texcoords"] = mi.Float(primitive["texcoords"].astype(np.float32).ravel())
        params["faces"] = mi.UInt32(indices.astype(np.uint32).ravel())
        params.update()
        return mesh


def emitters(mi, rig, direct):
    """Returns the Mitsuba emitters of a rig: its sun and point lights, and its sky unless `direct`."""
    result = {}
    sun = rig.get("sun")
    if sun:
        toward = np.asarray(sun["direction"], np.float64)
        result["sun"] = {"type": "directional", "direction": (-toward).tolist(),
                         "irradiance": {"type": "rgb", "value": (np.asarray(sun["color"]) * sun["illuminance"]).tolist()}}
    for number, light in enumerate(rig.get("points", [])):
        result[f"point{number}"] = {"type": "point", "position": light["position"],
                                    "intensity": {"type": "rgb",
                                                  "value": (np.asarray(light["color"]) * light["intensity"]).tolist()}}
    if not direct and rig.get("sky"):
        result["sky"] = {"type": "constant", "radiance": {"type": "rgb", "value": rig["sky"]["radiance"]}}
    return result


def sensor(mi, camera, width, height):
    """Returns the pinhole camera of a resolved manifest camera: eye, target, Y up, vertical field of view."""
    return mi.load_dict({
        "type": "perspective", "fov_axis": "y", "fov": camera["verticalFov"],
        "near_clip": camera["near"], "far_clip": camera["far"],
        "to_world": mi.ScalarTransform4f().look_at(origin=camera["eye"], target=camera["target"], up=[0, 1, 0]),
        "film": {"type": "hdrfilm", "width": width, "height": height, "rfilter": {"type": "box"},
                 "pixel_format": "rgb", "component_format": "float32"},
        "sampler": {"type": "independent"}})


def render_job(mi, scene, camera_sensor, spp, pass_spp, seed):
    """Renders `spp` samples per pixel in passes of `pass_spp` and returns the mean linear radiance, with the means
    of the even and of the odd passes, two independent estimates that measure the noise."""
    halves, counts, done, number = [0.0, 0.0], [0, 0], 0, 0
    while done < spp:
        count = min(pass_spp, spp - done)
        image = np.array(mi.render(scene, sensor=camera_sensor, spp=count, seed=seed * 1_000_003 + number), np.float64)
        halves[number % 2] = halves[number % 2] + image[:, :, :3] * count
        counts[number % 2] += count
        done += count
        number += 1
    total = (halves[0] + halves[1]) / spp
    if not counts[1]:
        return total, total, total
    return total, halves[0] / counts[0], halves[1] / counts[1]


def main():
    plan = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    settings = plan["renderer"]
    import mitsuba as mi
    import drjit as dr
    if mi.__version__ != settings["version"]:
        raise SystemExit(f"mitsuba {mi.__version__} is installed; the manifest pins {settings['version']}")
    mi.set_variant(settings["variant"])
    register_gltf_bsdf(mi, dr)
    print(f"engine mitsuba {mi.__version__} {settings['variant']}", flush=True)
    converter = SceneConverter(mi, dr, Path(plan["entry"]))
    scenes = {}
    for job in plan["jobs"]:
        started = time.monotonic()
        try:
            rig = job["rig"]
            for kind in ("full", "direct"):
                key = (rig["name"], kind)
                if key not in scenes:
                    depth = settings["maxDepth"] if kind == "full" else 2
                    description = {"type": "scene",
                                   "integrator": {"type": settings["integrator"], "max_depth": depth,
                                                  "rr_depth": settings["rrDepth"], "hide_emitters": False}}
                    description.update(emitters(mi, rig, kind == "direct"))
                    for number, shape in enumerate(converter.shapes):
                        description[f"shape{number}"] = shape
                    scenes = {k: v for k, v in scenes.items() if k[0] == rig["name"]}
                    scenes[key] = mi.load_dict(description)
                camera_sensor = sensor(mi, job["camera"], plan["width"], plan["height"])
                radiance, even, odd = render_job(mi, scenes[key], camera_sensor, plan["spp"], settings["passSpp"],
                                                 settings["seed"])
                for image, suffix in ((radiance, ""), (even, ".even"), (odd, ".odd")):
                    benchimage.write_pfm(Path(f"{job['prefix']}.{kind}{suffix}.pfm"), image * job["exposure"])
            print(f"ok {job['id']} {time.monotonic() - started:.1f}", flush=True)
        except Exception as error:  # noqa: BLE001 - every failure is reported on the job's line.
            print(f"error {job['id']} {type(error).__name__}: {error}".replace("\n", " "), flush=True)


if __name__ == "__main__":
    main()
