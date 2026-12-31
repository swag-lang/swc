#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Files saved by Blender 2.48 to 2.76, whose triangle counts and bounds Blender 5.3 gives for the
// same files, turned to Y up.

private func requireShape(fileName: string, triangles: u64, low, high: Vector3)->Scene
{
    var scene = expect Scene.load(testFixturePath(fileName))
    Swag.require(scene.triangleCount() == triangles, fileName)

    var box: Bounds
    let worlds = scene.worldTransforms()
    for node, index in scene.nodes where node.mesh != NoMesh
    {
        for primitive in scene.meshes[node.mesh].primitives
        {
            for position in primitive.positions
            {
                box.add(worlds[index].transformPoint(position))
            }
        }
    }

    Swag.require(box.min.isEqualEpsilon(low, 2e-3) and box.max.isEqualEpsilon(high, 2e-3), fileName)
    return #move scene
}

// Blender 2.48: triangle faces, Euler rotations alone, and a lamp of energy 1, which is 100 W.
#test
{
    let scene = requireShape("assimp-default-248.blend", 12, {-1, -1, -1}, {1, 1, 1})
    Swag.require(scene.cameras.count == 1 and scene.lights.count == 1)
    let camera = scene.cameras[0]
    Swag.require(Math.abs(camera.verticalFov.radians - 2 * Math.atan(36 / (70 * camera.aspect))) < 1e-5)
    Swag.require(Math.abs(scene.lights[0].intensity - 68300 / (4 * Math.ConstF32.Pi)) < 1)
}

#test
{
    let scene = requireShape("assimp-default-250.blend", 12, {-1, -1, -1}, {1, 1, 1})
    Swag.require(scene.cameras.count == 1 and scene.lights.count == 1)
    Swag.require(scene.ignoredExtensions.count == 1)
    Swag.require(scene.ignoredExtensions[0] == "Blender vertex colors of legacy face layers")
}

#test
{
    // Its Subdivision Surface modifier splits its 500 faces four levels down.
    let scene = requireShape("assimp-suzanne-252.blend", 251890, {-1.806, -0.269, -0.809}, {0.91, 1.413, 1.109})
    Swag.require(scene.ignoredExtensions.count == 1)
    Swag.require(scene.ignoredExtensions[0] == "approximate triangulation of Blender mesh 'Monkey'")
}

// Blender 2.69 area lamps: an energy of 1 is 25 pi watts, emitted by a square of side 1.
#test
{
    let scene = requireShape("assimp-arealight-269.blend", 12, {-1, -1, -1}, {1, 1, 1})
    Swag.require(scene.lights.count == 3)
    var found = false
    for light in scene.lights where light.kind == .Rect and light.width == 1
    {
        Swag.require(Math.abs(light.intensity - 25 * 683) < 1)
        found = true
    }

    Swag.require(found)
}

#test
{
    let scene = requireShape("assimp-default-276.blend", 12, {-1, -1, -1}, {1, 1, 1})
    Swag.require(scene.ignoredExtensions.isEmpty() and not scene.environment.isValid())
}
