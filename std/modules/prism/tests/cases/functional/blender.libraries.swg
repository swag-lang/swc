#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Every position is an instance of Blender 5.3's dependency graph, turned to Y up: the corner
// opposite the origin of a crate of side 1 and of a bolt of side 0.5.

private func requireCorners(scene: *const Scene, name: string, side: f32, expected: [..] const Vector3)
{
    var meshIndex = NoMesh
    for ref mesh, index in scene.meshes where mesh.name == name
    {
        Swag.require(meshIndex == NoMesh, "one shared mesh")
        meshIndex = cast(u32, index)
    }

    Swag.require(meshIndex != NoMesh, name)

    let worlds = scene.worldTransforms()
    var found = 0_u64
    for node, index in scene.nodes where node.mesh == meshIndex
    {
        let corner = worlds[index].transformPoint({side, side, 0})
        var known = false
        for wanted in expected
        {
            known = known or corner.isEqualEpsilon(wanted, 1e-4)
        }

        Swag.require(known, name)
        found += 1
    }

    Swag.require(found == expected.count, name)
}

private func hasNotice(scene: *const Scene, notice: string)->bool
{
    for known in scene.ignoredExtensions where deref known == notice
    {
        return true
    }

    return false
}

// Two instances of a linked collection and a local object that uses a linked mesh. The collection
// links a bolt from a further library, whose material comes from a third one, a folder above it,
// with its image. One linked library is missing.
#test
{
    let scene = expect Scene.load(testFixturePath("linked-5.3.blend"))
    requireCorners(ref scene, "CrateMesh", 1, [{-2, 0, -1}, {6, 0, -1}, {1, 0, -6}])
    requireCorners(ref scene, "BoltMesh", 0.5, [{-3.5, 2, -0.5}, {4.5, 2, -0.5}])

    Swag.require(scene.materials.count == 2)
    var textured = false
    for ref material in scene.materials where material.name == "Rust"
    {
        let image = scene.imageOf(material.texture(.BaseColor))
        Swag.require(image != NoImage and scene.images[image].width == 2)
        textured = true
    }

    Swag.require(textured)
    Swag.require(scene.ignoredExtensions.count == 2)
    Swag.require(hasNotice(ref scene, "Blender linked library not found: //library-5.3/gone-5.3.blend"))
    Swag.require(hasNotice(ref scene, "Blender linked libraries"))
}

// A library override moves the crate of a linked collection; its bolt stays as the library has it.
#test
{
    let scene = expect Scene.load(testFixturePath("override-5.3.blend"))
    requireCorners(ref scene, "CrateMesh", 1, [{1, 0, 2}])
    requireCorners(ref scene, "BoltMesh", 0.5, [{0.5, 2, -0.5}])
    Swag.require(scene.ignoredExtensions.isEmpty())
}

// A library above the folder of the file is not read.
#test
{
    let scene = expect Scene.load(testFixturePath("library-5.3/deeper/escape-5.3.blend"))
    Swag.require(scene.meshes.count == 1 and scene.materials.isEmpty())
    Swag.require(hasNotice(ref scene, "Blender linked library outside the folder of the file: //../paint-5.3.blend"))
}
