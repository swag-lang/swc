#global private

using Core, Core.Math

// Batch a 16 by 16 region from a file-backed catalog without expanding the whole map.
#[Swag.TestTag("stress")]
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 32, 2)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var placements: Array!{StreamCellPlacement}
    for index in 256
    {
        let x = cast(f32, index % 16) * 4
        let z = cast(f32, index / 16) * 4
        placements.add({17, Matrix4x4.createTranslation({x, 0, z})})
    }

    let proxy = expect scene.buildHlod(placements.toSlice())
    Swag.require(proxy.primitives.count == 1)
    let part = ref proxy.primitives[0]
    let source = ref scene.meshes[17].primitives[0]
    Swag.require(part.indices.count > 0 and part.indices.count <= source.deferred.indexCount * 64)
    Swag.require(part.positions.count < source.deferred.vertexCount * 256)
    Swag.require(part.bounds().size().x > 60 and part.bounds().size().z > 60)
    for ref mesh in scene.meshes
    {
        Swag.require(mesh.primitives[0].positions.isEmpty())
    }
}

// Build six levels near a far corner of the grid. Batching alone must preserve
// every triangle, including those at the far edge of the final region.
#[Swag.TestTag("stress")]
#test
{
    var scene = texturedSquares(1, {})
    var nodes: Array!{HlodCell}
    for index in 4096
    {
        let x = Swag.S32.Max - 63 + cast(s32, index % 64)
        let z = Swag.S32.Min + cast(s32, index / 64)
        var leaf = HlodCell{WorldCell{x, z}}
        leaf.placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
        nodes.add(#move leaf)
    }

    for level in 6
    {
        var parents = expect scene.buildHlodLevel(nodes.toSlice(), 128, ratio: 1)
        Swag.require(parents.count * 4 == nodes.count)
        for ref node in parents
        {
            Swag.require(node.children.count == 4 and node.level == level + 1)
            Swag.require(node.placements[0].mesh == level + 1)
        }

        nodes = #move parents
    }

    Swag.require(nodes.count == 1 and scene.meshes.count == 7)
    // Without reuse each of the six levels stores all 8,192 triangles.
    var stored: u64
    for ref proxy, index in scene.meshes where index
    {
        stored += proxy.primitives[0].triangleCount()
    }

    Swag.require(stored == 10_920)
    let mesh = ref scene.meshes[nodes[0].placements[0].mesh]
    Swag.require(mesh.primitives.count == 1 and mesh.primitives[0].triangleCount() == 8192)
    let size = mesh.primitives[0].bounds().size()
    Swag.require(size.x == 63 * 128 + 2 and size.z == 63 * 128)
}
