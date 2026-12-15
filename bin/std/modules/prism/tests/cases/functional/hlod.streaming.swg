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

// Reversals reuse the same instances. Cancelling either side must clear the mask
// even when a slot is reused or a second render world consumes incremental updates.
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world, mirror: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let children: [2] u64 = [1, 2]
    expect cells.prefetch(0, placements)
    expect cells.prefetch(1, placements)
    Swag.require(cells.trySetDetail(0, children, false))
    Swag.require(not cells.advanceDetail(0, children, true, 0.125))
    expect cells.prefetch(2, placements)
    Swag.require(not cells.advanceDetail(0, children, true, -1))
    Swag.require(not cells.advanceDetail(0, children, true, 0))
    Swag.require(world.instanceCount() == 1 and world.cellFades[0] == 0)
    Swag.require(not cells.advanceDetail(0, children, true, 0.125))
    Swag.require(world.instanceCount() == 3 and world.cellFades[0] == -0.5)
    Swag.require(world.cellFades[1] == 0.5 and world.cellFades[2] == 0.5)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(not cells.advanceDetail(0, [2, 1], true, 0.125))
    Swag.require(not cells.trySetDetail(1, [2], false))
    Swag.require(not cells.advanceDetail(0, children, false, 0.0625))
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.cellFades[0] == -0.25 and mirror.cellFades[2] == 0.25)
    Swag.require(cells.remove(1) and world.instanceCount() == 1 and world.cellFades[0] == 0)
    expect cells.prefetch(1, placements)
    Swag.require(cells.advanceDetail(0, children, true, 0, 0))
    Swag.require(not cells.advanceDetail(0, children, false, 0.125))
    Swag.require(cells.remove(0) and world.instanceCount() == 2 and world.slotCount() == 2)
    for fade in world.cellFades
    {
        Swag.require(fade == 0)
    }

    expect cells.prefetch(0, placements)
    Swag.require(not cells.advanceDetail(0, children, false, 0.125))
    cells.clear()
    Swag.require(world.instanceCount() == 0)
    expect cells.prefetch(0, placements)
    Swag.require(cells.trySetDetail(0, children, false))
}

// A sparse grid that spans the signed range must retain unit offsets within each
// parent. A second generation combines adjacent parents without changing base units.
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    var leaves: [5] HlodCell
    leaves[0].origin = {Swag.S32.Min, -4}
    leaves[1].origin = {Swag.S32.Max, -1}
    leaves[2].origin = {Swag.S32.Min + 1, -3}
    leaves[3].origin = {Swag.S32.Min + 2, -4}
    leaves[4].origin = {Swag.S32.Max - 1, -2}
    for ref leaf in leaves
    {
        leaf.placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    }

    leaves[3].placements[0].mesh = 42
    var rejected: Swag.Error
    discard catch scene.buildHlodLevel(leaves, 128) into rejected
    Swag.require(not rejected.isEmpty() and scene.meshes.count == 1)
    leaves[3].placements[0].mesh = 0
    let parents = expect scene.buildHlodLevel(leaves, 128, ratio: 1)
    Swag.require(parents.count == 3 and scene.meshes.count == 4)
    Swag.require(parents[0].children.count == 2 and parents[0].children[1] == 2)
    Swag.require(parents[1].origin.x == Swag.S32.Max - 1 and parents[1].origin.z == -2)
    let upper = expect scene.buildHlodLevel(parents.toSlice(), 128, ratio: 1)
    Swag.require(upper.count == 2 and upper[0].level == 2 and upper[0].placements[0].mesh == 4)
    let vertices = scene.meshes[4].primitives[0].positions.toSlice()
    Swag.require(vertices.count == 12 and vertices[4].x == vertices[0].x + 128)
    Swag.require(vertices[4].z == vertices[0].z + 128 and vertices[8].x == vertices[0].x + 256)

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.setGridOrigin(leaves[0].origin, 128)
    expect cells.prefetchHlod(10, ref upper[0])
    expect cells.prefetchHlod(11, ref parents[0])
    expect cells.prefetchHlod(12, ref parents[2])
    Swag.require(cells.trySetDetail(10, [11, 12], false))
    Swag.require(not cells.advanceDetail(10, [11, 12], true, 0.125))
    expect cells.setGridOrigin(leaves[2].origin, 128)
    Swag.require(world.transforms[0].m[3, 0] == -128 and world.transforms[1].m[3, 0] == -128)
    Swag.require(world.transforms[2].m[3, 0] == 128 and world.cellFades[2] == 0.5)
    Swag.require(cells.advanceDetail(10, [11, 12], true, 0.125))
}

// Identical blocks can be separated by unrelated cells. A different material or
// a small local displacement must keep its own mesh, even at extreme grid origins.
#test
{
    var scene = texturedSquares(2, {})
    var leaves: [4] HlodCell
    leaves[0].origin = {Swag.S32.Min, 0}
    leaves[1].origin = {-2, 0}
    leaves[2].origin = {0, 0}
    leaves[3].origin = {Swag.S32.Max - 1, 0}
    for ref leaf in leaves
    {
        leaf.placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    }

    leaves[1].placements[0].mesh = 1
    leaves[2].placements[0].transform = Matrix4x4.createTranslation({0.125, 0, 0})
    let blocks = expect scene.buildHlodLevel(leaves, 128, ratio: 1)
    Swag.require(blocks.count == 4 and scene.meshes.count == 5)
    Swag.require(blocks[0].placements[0].mesh == 2 and blocks[3].placements[0].mesh == 2)
    Swag.require(blocks[1].placements[0].mesh == 3 and blocks[2].placements[0].mesh == 4)
    Swag.require(blocks[3].children[0] == 3 and blocks[3].origin.x == Swag.S32.Max - 1)
    Swag.require(scene.meshes[3].primitives[0].material == 1)
    Swag.require(scene.meshes[4].primitives[0].positions[0].x == scene.meshes[2].primitives[0].positions[0].x + 0.125)
}

// The same source can feed different material slots in neighboring blocks.
// Reusing the source topology must not reuse a destination's vertex offsets.
#test
{
    var scene = texturedSquares(3, {})
    scene.meshes[2].primitives[0].material = 1
    var leaves: [2] HlodCell
    leaves[1].origin = {2, 0}
    let identity = Matrix4x4.createIdentity()
    leaves[0].placements.add(StreamCellPlacement{0, identity})
    for ref leaf in leaves
    {
        leaf.placements.add(StreamCellPlacement{1, identity})
        leaf.placements.add(StreamCellPlacement{2, Matrix4x4.createTranslation({4, 0, 0})})
    }

    leaves[1].placements.add(StreamCellPlacement{1, Matrix4x4.createTranslation({8, 0, 0})})
    let blocks = expect scene.buildHlodLevel(leaves, 128, ratio: 1)
    Swag.require(blocks.count == 2 and scene.meshes.count == 5)
    let left  = ref scene.meshes[3].primitives
    let right = ref scene.meshes[4].primitives
    Swag.require(left.count == 2 and right.count == 1)
    Swag.require(left[0].material == 0 and left[1].material == 1 and right[0].material == 1)
    Swag.require(left[1].positions.count == 8 and right[0].positions.count == 12)
    Swag.require(left[1].indices[6] == 4 and right[0].indices[12] == 8)
    Swag.require(left[1].positions[4].x == right[0].positions[8].x)
}
