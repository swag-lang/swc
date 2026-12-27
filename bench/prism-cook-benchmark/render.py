"""Render the glTF in Blender with three fixed cameras and a studio light."""

from pathlib import Path
import sys

import bpy
from mathutils import Vector

VIEWS = {
    'overview': ((11, -23, 12), (0, 0, 4.65), 13.15),
    'intrados': ((2.3, -6.6, 3.4), (0.9, 0, 7.67), 4.4),
    'masonry': ((7.6, -8.7, 6.7), (3.7, -0.1, 4.65), 3.4),
}


def main():
    asset, output = map(Path, sys.argv[sys.argv.index('--') + 1:])
    output.mkdir(parents=True, exist_ok=True)
    bpy.ops.wm.read_factory_settings(use_empty=True)
    bpy.ops.import_scene.gltf(filepath=str(asset.resolve()), merge_vertices=False)
    scene = bpy.context.scene
    scene.render.engine = 'BLENDER_WORKBENCH'
    scene.render.resolution_x = 1400
    scene.render.resolution_y = 1200
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = 'PNG'
    scene.display.render_aa = '16'
    shading = scene.display.shading
    shading.light = 'STUDIO'
    shading.studio_light = 'paint.sl'
    shading.color_type = 'SINGLE'
    shading.single_color = (0.54, 0.43, 0.32)
    shading.background_type = 'WORLD'
    scene.world = bpy.data.worlds.new('Studio backdrop')
    scene.world.color = (0.035, 0.048, 0.065)
    shading.show_cavity = True
    shading.cavity_type = 'BOTH'
    shading.curvature_ridge_factor = 1.15
    shading.curvature_valley_factor = 1.05
    shading.cavity_ridge_factor = 1.05
    shading.cavity_valley_factor = 1.0
    scene.view_settings.view_transform = 'Standard'
    camera_data = bpy.data.cameras.new('Benchmark camera')
    camera_data.type = 'ORTHO'
    camera = bpy.data.objects.new('Benchmark camera', camera_data)
    scene.collection.objects.link(camera)
    scene.camera = camera
    for name, (location, target, scale) in VIEWS.items():
        camera.location = location
        camera.rotation_euler = (Vector(target) - camera.location).to_track_quat('-Z', 'Y').to_euler()
        camera_data.ortho_scale = scale
        scene.render.filepath = str((output / f'{name}.png').resolve())
        bpy.ops.render.render(write_still=True)


if __name__ == '__main__':
    main()
