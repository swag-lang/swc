#global #[Swag.StrictSafety]
#global private

using Core

// The same descriptor is usable after the importer's buffers have gone away.
#test
{
    var files = documentFiles()
    let path = Path.combine(files.directory, "static.mesh")
    files.names.add(String.from("static.mesh"))
    let source = writeWavesDocument(ref files, 48, 0.025)
    var scene = expect Scene.load(source)
    let part = ref scene.meshes[0].primitives[0]
    let triangles = scene.triangleCount()
    let bounds = scene.bounds()
    let file = expect PrimitiveFile.saveStatic(path, part)
    requireError(try PrimitiveFile.saveStatic(path, part))
    deref part = Primitive{material: part.material, deferred: file}
    Swag.require(scene.triangleCount() == triangles and triangles > 0)

    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    for _ in 2
    {
        var device: RecordingDevice
        let gpu: IDevice = ref device
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: cache, racyWindow: 0}})
        expect renderer.upload(ref scene)
        var world: RenderWorld
        world.extract(ref scene)
        let target = expect gpu.createTarget({width: 16, height: 16})
        defer gpu.destroyTarget(target)
        var camera: OrbitCamera
        camera.fit(bounds)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
        Swag.require(renderer.meshStreamingStats().residentBytes > 0)
    }
}

#test
{
    var files = documentFiles()
    let path = Path.combine(files.directory, "uv.mesh")
    files.names.add(String.from("uv.mesh"))
    var part: Primitive
    part.positions.add([Math.Vector3{}, {1, 0, 0}, {0, 1, 0}])
    part.indices.add([0_u32, 1, 3])
    requireError(try PrimitiveFile.saveStatic(path, ref part))
    part.indices[2] = 2
    part.texCoordSets.resize(2)
    part.texCoordSets[1].resize(2)
    requireError(try PrimitiveFile.saveStatic(path, ref part))
    Swag.require(not File.exists(path))
    part.texCoordSets[1].resize(3)
    let file = expect PrimitiveFile.saveStatic(path, ref part)
    Swag.require(not file.hasTexCoords(0) and file.hasTexCoords(1) and not file.hasTexCoords(32))
    var bytes = expect File.readAllBytes(path)
    bytes[0] ^= 1
    requireError(try file.decode([bytes.toSlice()]))
}

// A shared file can acquire a different normal map from each placement's material.
#test
{
    var files = documentFiles()
    let path = Path.combine(files.directory, "shared.mesh")
    files.names.add(String.from("shared.mesh"))
    var part: Primitive
    part.positions.add([Math.Vector3{}, {1, 0, 0}, {0, 1, 0}])
    part.normals.add([Math.Vector3{0, 0, 1}, {0, 0, 1}, {0, 0, 1}])
    part.indices.add([0_u32, 1, 2])
    part.texCoordSets.resize(2)
    part.texCoordSets[0].add([Math.Vector2{}, {1, 0}, {0, 1}])
    part.texCoordSets[1].add([Math.Vector2{}, {0, 1}, {1, 0}])
    let file = expect PrimitiveFile.saveStatic(path, ref part)
    let bytes = expect File.readAllBytes(path)
    let stored = expect file.decode([bytes.toSlice()])
    Swag.require(stored.tangents.isEmpty())

    var scene: Scene
    var mesh: Mesh
    for coordinate in 2
    {
        var normalMaterial: Material
        normalMaterial.setTexture(.Normal, {texture: 0, texCoord: cast(u32, coordinate)})
        scene.materials.add(#move normalMaterial)
        mesh.primitives.add({material: cast(u32, coordinate), deferred: file})
    }

    scene.meshes.add(#move mesh)
    scene.generateTangents()
    let first = ref scene.meshes[0].primitives[0].deferred
    let second = ref scene.meshes[0].primitives[1].deferred
    Swag.require(first.decodeIdentity(0) != second.decodeIdentity(0))
    let a = expect first.decode([bytes.toSlice()])
    let b = expect second.decode([bytes.toSlice()])
    Swag.require(a.tangents.count == 3 and b.tangents.count == 3)
    Swag.require(a.tangents[0].x > 0.99 and b.tangents[0].y > 0.99)
    Swag.require(a.tangents[0].w * b.tangents[0].w < 0)
}
