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
