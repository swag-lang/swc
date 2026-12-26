"""Render a pose extracted by reference_input.py in Blender Cycles."""

import argparse
import json
from math import cos, radians, sin
from pathlib import Path
import sys

import bpy
from mathutils import Matrix, Vector
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from capture import CAMERAS


# USD Y-up to Blender Z-up, preserving handedness.
AXES = Matrix(((1, 0, 0, 0), (0, 0, -1, 0), (0, 1, 0, 0), (0, 0, 0, 1)))


def material(obj):
    name = obj["name"]
    inputs = obj["inputs"]
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    links = mat.node_tree.links
    bsdf = nodes.get("Principled BSDF")
    roughness = inputs.get("roughness", 0.45)
    color = (*inputs.get("diffuseColor", (0.18, 0.18, 0.18)), 1)
    if obj["fiber"]:
        nodes.remove(bsdf)
        bsdf = nodes.new("ShaderNodeBsdfHairPrincipled")
        bsdf.inputs["Color"].default_value = color
        bsdf.inputs["Roughness"].default_value = roughness
        bsdf.inputs["Radial Roughness"].default_value = roughness
        bsdf.inputs["Offset"].default_value = radians(2.2)
        bsdf.inputs["IOR"].default_value = 1.5
        links.new(bsdf.outputs[0], nodes.get("Material Output").inputs["Surface"])
        if obj.get("color"):
            attr = nodes.new("ShaderNodeAttribute")
            attr.attribute_name = "groom_color"
            links.new(attr.outputs["Color"], bsdf.inputs["Color"])
    else:
        bsdf.inputs["Base Color"].default_value = color
        bsdf.inputs["Roughness"].default_value = roughness
        bsdf.inputs["IOR"].default_value = inputs.get("ior", 1.45)
        bsdf.inputs["Specular IOR Level"].default_value = 0.5 * inputs.get("specular_weight", 1)
        bsdf.inputs["Transmission Weight"].default_value = inputs.get("transmission_weight", 0)
        bsdf.inputs["Subsurface Weight"].default_value = inputs.get("subsurface_weight", 0)
        bsdf.inputs["Subsurface Scale"].default_value = inputs.get("subsurface_radius", 0.004)
        bsdf.inputs["Subsurface Radius"].default_value = inputs.get("subsurface_radius_scale", (1, 0.4, 0.18))
        if obj.get("color"):
            attr = nodes.new("ShaderNodeVertexColor")
            attr.layer_name = "groom_color"
            links.new(attr.outputs["Color"], bsdf.inputs["Base Color"])
    return mat


def cache_object(obj, arrays):
    name, kind = obj["name"], obj["kind"]
    matrix = AXES @ Matrix(obj["matrix"]).transposed()
    if kind == "SphereLight":
        light = bpy.data.lights.new(name, "POINT")
        light.color = obj["color"]
        light.shadow_soft_size = obj["radius"]
        # The USD sphere input is emitted radiance. An isotropic sphere emits over
        # its surface area and the cosine-weighted hemisphere at each point.
        light.energy = obj["intensity"] * (2 * np.pi * obj["radius"]) ** 2
        item = bpy.data.objects.new(name, light)
        bpy.context.collection.objects.link(item)
    elif kind == "Sphere":
        bpy.ops.mesh.primitive_uv_sphere_add(segments=48, ring_count=32)
        item = bpy.context.object
        item.name = name
        item.data.materials.append(material(obj))
        item.data.polygons.foreach_set("use_smooth", np.ones(len(item.data.polygons), dtype=bool))
    elif kind == "Mesh":
        mesh = bpy.data.meshes.new(name)
        indices = arrays[f"{name}.faceVertexIndices"]
        points = arrays[f"{name}.points"]
        counts = arrays[f"{name}.faceVertexCounts"]
        faces = np.split(indices, np.cumsum(counts)[:-1])
        mesh.from_pydata(points.tolist(), [], [face.tolist() for face in faces])
        mesh.polygons.foreach_set("use_smooth", np.ones(len(mesh.polygons), dtype=bool))
        mesh.normals_split_custom_set_from_vertices(arrays[f"{name}.normals"].tolist())
        if obj.get("color"):
            colors = mesh.color_attributes.new("groom_color", "FLOAT_COLOR", "POINT")
            values = arrays[f"{name}.color"]
            colors.data.foreach_set("color", np.c_[values, np.ones(len(values))].astype("f").ravel())
        mesh.materials.append(material(obj))
        item = bpy.data.objects.new(name, mesh)
        bpy.context.collection.objects.link(item)
    else:
        curves = bpy.data.hair_curves.new(name)
        curves.add_curves(arrays[f"{name}.curveVertexCounts"].tolist())
        curves.attributes["position"].data.foreach_set("vector", arrays[f"{name}.points"].astype("f").ravel())
        radius = curves.attributes.new("radius", "FLOAT", "POINT")
        radius.data.foreach_set("value", 0.5 * arrays[f"{name}.widths"].astype("f"))
        if obj.get("color"):
            values = arrays[f"{name}.color"]
            colors = curves.attributes.new("groom_color", "FLOAT_COLOR", "CURVE")
            colors.data.foreach_set("color", np.c_[values, np.ones(len(values))].astype("f").ravel())
        curves.materials.append(material(obj))
        item = bpy.data.objects.new(name, curves)
        bpy.context.collection.objects.link(item)
    item.matrix_world = matrix


def render(args):
    with np.load(args.pose) as arrays:
        for obj in json.loads(str(arrays["objects"])):
            cache_object(obj, arrays)
    target, distance = CAMERAS[args.style]
    yaw, pitch = radians(23), radians(5)
    origin = Vector(target) + distance * Vector((sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)))
    camera = bpy.data.cameras.new("Matched camera")
    camera.sensor_fit = "VERTICAL"
    camera.angle_y = radians(38)
    camera.clip_start = 0.025
    cam = bpy.data.objects.new("Matched camera", camera)
    bpy.context.collection.objects.link(cam)
    cam.location = AXES.to_3x3() @ origin
    cam.rotation_euler = (AXES.to_3x3() @ (Vector(target) - origin)).to_track_quat("-Z", "Y").to_euler()
    scene = bpy.context.scene
    scene.camera = cam
    world = bpy.data.worlds.new("Studio")
    world.use_nodes = True
    background = world.node_tree.nodes.get("Background")
    background.inputs["Color"].default_value = (0.13, 0.17, 0.23, 1)
    background.inputs["Strength"].default_value = 0.55
    scene.world = world
    scene.render.engine = "CYCLES"
    scene.cycles.samples = args.samples
    scene.cycles.adaptive_threshold = 0.012
    scene.cycles.use_denoising = False
    scene.cycles.max_bounces = args.bounces
    scene.cycles.glossy_bounces = 8
    scene.cycles.transmission_bounces = 8
    scene.cycles.hair_shape = "THICK"
    scene.cycles.hair_subdivisions = 0
    scene.render.resolution_x = args.size
    scene.render.resolution_y = args.size
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "OPEN_EXR"
    scene.render.image_settings.color_depth = "32"
    scene.render.filepath = str(args.output.resolve())
    bpy.ops.render.render(write_still=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pose", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--style", required=True, choices=CAMERAS)
    parser.add_argument("--size", type=int, default=512)
    parser.add_argument("--samples", type=int, default=256)
    parser.add_argument("--bounces", type=int, default=12)
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1 :])
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.delete(use_global=False)
    render(args)


if __name__ == "__main__":
    main()
