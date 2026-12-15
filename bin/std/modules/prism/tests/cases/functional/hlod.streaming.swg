#global private

using Core, Core.Math

// Only the selected deferred meshes are materialized. Repeated placements share one
// simplified topology and the resulting proxy can itself feed a coarser group.
#test
{
    var files = documentFiles()
    let path  = writeSpheresDocument(ref files, 3, 2)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let source = ref scene.meshes[0].primitives[0]
    let triangles = source.deferred.indexCount / 3
    let placements: [2] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}, {0, Matrix4x4.createTranslation({4, 0, 0})}]
    var proxy = expect scene.buildHlod(placements, ratio: 0.5)
    Swag.require(source.positions.isEmpty() and proxy.primitives.count == 1)
    let part = ref proxy.primitives[0]
    Swag.require(part.triangleCount() > 0 and part.triangleCount() <= triangles)
    Swag.require(part.positions.count < 2 * source.deferred.vertexCount)
    for index in part.indices
    {
        Swag.require(index < part.positions.count)
    }

    let half = part.positions.count / 2
    for index in half
    {
        Swag.require(part.positions[index + half].x == part.positions[index].x + 4)
    }

    scene.meshes.add(#move proxy)
    let group: [1] StreamCellPlacement = [{3, Matrix4x4.createIdentity()}]
    let parent = expect scene.buildHlod(group, ratio: 0.5)
    Swag.require(parent.primitives[0].triangleCount() < scene.meshes[3].primitives[0].triangleCount())
}

// A mirrored placement must preserve front faces, tangent handedness and material seams.
#test
{
    var scene = texturedSquares(2, {})
    let source = ref scene.meshes[0].primitives[0]
    for 4
    {
        source.tangents.add({1, 0, 0, 1})
        source.colors.add({1, 0, 0, 1})
    }

    let identity = Matrix4x4.createIdentity()
    let mirror = Matrix4x4.createScale({-2, 1, 1})
    let placements: [3] StreamCellPlacement = [{0, identity}, {1, identity}, {0, mirror}]
    let proxy = expect scene.buildHlod(placements, ratio: 1)
    Swag.require(proxy.primitives.count == 2 and proxy.primitives[1].material == 1)
    let part = ref proxy.primitives[0]
    Swag.require(part.material == 0 and part.positions.count == 8 and part.indices.count == 12)
    Swag.require(part.indices[6] == 4 and part.indices[7] == 6 and part.indices[8] == 5)
    Swag.require(part.tangents[4].x == -1 and part.tangents[4].w == -1)
    Swag.require(part.normals[4].z == 1 and part.colors[4].x == 1)
    Swag.require(part.texCoordSets[0].count == 8 and part.texCoordSets[0][4].y == 1)

    var invalid: Swag.Error
    discard catch scene.buildHlod(placements, ratio: 0) into invalid
    Swag.require(not invalid.isEmpty())
    let singular: [1] StreamCellPlacement = [{0, Matrix4x4.createScale({0, 1, 1})}]
    var rejected: Swag.Error
    discard catch scene.buildHlod(singular) into rejected
    Swag.require(not rejected.isEmpty())
}
