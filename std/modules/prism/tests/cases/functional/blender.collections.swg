#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Blender's evaluated viewport shows the original and two instances of the same mesh. Both
// nested instances use collection offsets and the prototype's off-scene parent. None of the
// viewport-disabled objects or the saved view layer's excluded instancer is part of the scene.
#test
{
    let path   = testFixturePath("collection-instances-5.3.blend")
    let scene  = expect Scene.load(path, {maxVertices: 3, maxIndices: 3, maxInstances: 2})
    let worlds = scene.worldTransforms()
    Swag.require(scene.meshes.count == 1 and scene.triangleCount() == 3)
    Swag.require(scene.animations.count == 1 and scene.animations[0].name == "Nested movement")
    Swag.require(scene.animations[0].channels.count == 2)
    var prototypes: [2] u32 = [Swag.U32.Max, Swag.U32.Max]
    var standalone = false
    for ref node, index in scene.nodes where node.mesh != NoMesh
    {
        Swag.require(node.mesh == 0)
        let origin = worlds[index].transformPoint({})
        if node.name == "Standalone"
        {
            Swag.require(origin.isEqualEpsilon({-4, 0, 0}, 1e-5))
            standalone = true
        }
        else
        {
            Swag.require(node.name == "Prototype")
            let placement = origin.x > 0 ? 0 : 1
            Swag.require(prototypes[placement] == Swag.U32.Max)
            prototypes[placement] = cast(u32, index)
        }
    }

    Swag.require(standalone and prototypes[0] != Swag.U32.Max and prototypes[1] != Swag.U32.Max)

    // Sampled from Blender's dependency graph at frames 1 and 25, in Prism coordinates.
    let basis:    [3] Vector3       = [{}, {1, 0, 0}, {0, 1, 0}]
    let expected: [2, 2, 3] Vector3 = [
        [[{4.5, 2, -4}, {3.5, 2, -4}, {4.5, 2, -2}], [{-4, 4.5, 1}, {-4, 5.5, 1}, {-5, 4.5, 1}]],
        [[{4.5, 2, -8}, {3.5, 2, -8}, {4.5, 2, -6}], [{-2, 4.5, 1}, {-2, 5.5, 1}, {-3, 4.5, 1}]]]
    let rig      = AnimationRig.create(ref scene)
    var instance = AnimationInstance.create(ref rig)
    instance.players.add({clip: 0, looping: false})
    for sample in 2
    {
        instance.players[0].time = cast(f32, sample)
        instance.evaluateNodes()
        for node, placement in prototypes
        {
            let world = instance.nodeWorld(node)
            for point, axis in basis
            {
                Swag.require(world.transformPoint(point).isEqualEpsilon(expected[sample, placement, axis], 1e-5))
            }
        }
    }

    requireError(try Scene.load(path, {maxNodes: 8}), Errors.OverflowError)
    requireError(try Scene.load(path, {maxInstances: 1}), Errors.OverflowError)
}

// Make a prototype's nested instancer refer to its own enclosing collection.
#test
{
    let path       = testFixturePath("collection-instances-5.3.blend")
    let compressed = expect File.readAllBytes(path)
    var raw        = expect Compress.Zstd.decompress(compressed.toSlice(), 1024 * 1024)
    var document   = Blender.Document{reader: {bytes: raw.toSlice()}}
    expect document.read()
    Swag.require(not document.reader.bigEndian)
    var address, offset: u64
    for block in document.blocks where block.code == #run Blender.blockCode("OB")
    {
        let object = expect document.record(block, "Object")
        let name   = expect document.idName(object)
        if name == "First placement"
        {
            let field = expect document.fieldAny(object, "instance_collection", "dup_group")
            address = expect document.pointer(object, field)
        }
        else if name == "Nested"
        {
            let field = expect document.fieldAny(object, "instance_collection", "dup_group")
            offset = expect document.fieldOffset(object, field, 8)
        }
    }

    Swag.require(address and offset)
    for byte in 8_u32
    {
        raw[offset + byte] = cast #wrap (u8, address >> (byte * 8))
    }

    requireError(try Scene.decode(raw.toSlice(), path), Errors.InvalidFormatError)
}
