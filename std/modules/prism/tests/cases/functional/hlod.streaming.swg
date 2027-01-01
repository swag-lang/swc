#global private

using Core, Core.Math

// Only the selected deferred meshes are materialized. Repeated placements share one
// simplified topology and the resulting proxy can itself feed a coarser group.
#test
{
    var files     = documentFiles()
    let path      = writeSpheresDocument(ref files, 3, 2)
    var scene     = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    let source    = ref scene.meshes[0].primitives[0]
    let triangles = source.deferred.indexCount / 3
    let placements: [2] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}, {0, Matrix4x4.createTranslation({4, 0, 0})}]
    var proxy     = expect scene.buildHlod(placements, ratio: 0.5)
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
    var scene  = texturedSquares(2, {})
    let source = ref scene.meshes[0].primitives[0]
    for _ in 4
    {
        source.tangents.add({1, 0, 0, 1})
        source.colors.add({1, 0, 0, 1})
    }

    let identity = Matrix4x4.createIdentity()
    let mirror   = Matrix4x4.createScale({-2, 1, 1})
    let placements: [3] StreamCellPlacement = [{0, identity}, {1, identity}, {0, mirror}]
    let proxy    = expect scene.buildHlod(placements, ratio: 1)
    Swag.require(proxy.primitives.count == 2 and proxy.primitives[1].material == 1)
    let part = ref proxy.primitives[0]
    Swag.require(part.material == 0 and part.positions.count == 8 and part.indices.count == 12)
    Swag.require(part.indices[6] == 4 and part.indices[7] == 6 and part.indices[8] == 5)
    Swag.require(part.tangents[4].x == -2 and part.tangents[4].w == -1)
    Swag.require(part.normals[4].z == 1 and part.colors[4].x == 1)
    Swag.require(part.texCoordSets[0].count == 8 and part.texCoordSets[0][4].y == 1)

    requireError(try scene.buildHlod(placements, ratio: 0))
    let singular: [1] StreamCellPlacement = [{0, Matrix4x4.createScale({0, 1, 1})}]
    requireError(try scene.buildHlod(singular))
}

// Reversals reuse the same instances. Cancelling either side must clear the mask
// even when a slot is reused or a second render world consumes incremental updates.
#test
{
    var scene = texturedSquares(1, {})
    scene.roots.clear()
    scene.materials[0].setTexture(.BaseColor, {})
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var world, mirror: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    let placements: [1] StreamCellPlacement = [{0, Matrix4x4.createIdentity()}]
    let children:   [2] u64 = [1, 2]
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
    Swag.require(not RenderWorld.tracesCell(world.cellFades[0]) and RenderWorld.tracesCell(world.cellFades[1]))
    let detailedRevision = world.placementRevision
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(not cells.advanceDetail(0, [2, 1], true, 0.125))
    Swag.require(not cells.trySetDetail(1, [2], false))
    Swag.require(not cells.advanceDetail(0, children, false, 0.0625))
    Swag.require(handoff.publish(ref world) and handoff.receive(ref mirror) == 1)
    Swag.require(mirror.cellFades[0] == -0.25 and mirror.cellFades[2] == 0.25)
    Swag.require(world.placementRevision != detailedRevision)
    Swag.require(RenderWorld.tracesCell(mirror.cellFades[0]) and not RenderWorld.tracesCell(mirror.cellFades[2]))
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
    Swag.require(cells.cells.capacity and cells.fades.capacity)
    cells.clear()
    Swag.require(world.instanceCount() == 0 and not cells.cells.capacity and not cells.fades.capacity)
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
    requireError(try scene.buildHlodLevel(leaves, 128))
    Swag.require(scene.meshes.count == 1)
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
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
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

    leaves[1].placements[0].mesh      = 1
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

// Reopen a disk level without the source catalog. Shared blocks refer to one
// stream, and the inactive source stays unloaded throughout the handoff.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "blocks.hlod")
    files.names.add("blocks.hlod")
    scope
    {
        let source  = writeSpheresDocument(ref files, 2, 2)
        var catalog = expect Scene.load(source.toString(), {deferMeshBuffers: true})
        var leaves: [3] HlodCell
        for ref leaf, index in leaves
        {
            leaf.origin.x = cast(s32, index * 2)
            leaf.placements.add(StreamCellPlacement{cast(u32, index % 2), Matrix4x4.createIdentity()})
        }

        let built = expect catalog.buildHlodLevel(leaves, 128, storagePath: path.toString())
        Swag.require(built.count == 3 and catalog.meshes.count == 4)
        Swag.require(catalog.meshes[2].primitives[0].positions.isEmpty())
        Swag.require(not catalog.meshes[2].primitives[0].deferred.isEmpty())
        let next = expect catalog.buildHlodLevel(built.toSlice(), 128)
        Swag.require(next.count == 2 and catalog.meshes[4].primitives[0].positions.count > 0)
    }

    var scene: Scene
    requireError(try scene.loadHlodLevel(path.toString(), 64))
    Swag.require(scene.meshes.isEmpty())
    let blocks = expect scene.loadHlodLevel(path.toString(), 128)
    Swag.require(scene.meshes.count == 2 and blocks.count == 3)
    Swag.require(blocks[0].placements[0].mesh == 0 and blocks[2].placements[0].mesh == 0)
    Swag.require(blocks[2].origin.x == 4 and blocks[2].children[0] == 2 and blocks[2].level == 1)
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {directory: cache, racyWindow: 0}})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.setGridOrigin({}, 128)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    let idle = renderer.meshStreamingStats()
    Swag.require(idle.primitives == 2 and idle.active == 0 and idle.residentBytes == 0)
    expect cells.prefetchHlod(1, ref blocks[0])
    expect cells.prefetchHlod(3, ref blocks[2])
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    let active = renderer.meshStreamingStats()
    Swag.require(cells.isReady(1) and cells.isReady(3) and active.active == 1 and active.residentBytes > 0)
    cells.remove(1)
    Swag.require(cells.isReady(3))
    cells.remove(3)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().residentBytes == 0)
    expect cells.prefetchHlod(2, ref blocks[1])
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1)
    Swag.require(cells.isReady(2) and renderer.meshStreamingStats().active == 1)
}

// The index is checked immediately. A damaged payload fails only when decoded.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "region.hlod")
    files.names.add("region.hlod")
    var scene = texturedSquares(1, {})
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    discard expect scene.buildHlodLevel(leaves, 32, ratio: 1, storagePath: path.toString())
    var bytes = expect File.readAllBytes(path.toString())
    bytes[bytes.count - 1] ^= 1
    discard expect File.writeAllBytes(path.toString(), bytes.toSlice())
    let reopened = expect scene.loadHlodLevel(path.toString(), 32)
    requireError(try scene.buildHlod(reopened[0].placements.toSlice()))
    bytes[40] ^= 1
    discard expect File.writeAllBytes(path.toString(), bytes.toSlice())
    requireError(try scene.loadHlodLevel(path.toString(), 32))
    Swag.require(scene.meshes.count == 3)
}

// Preserve sparse UV streams, colors, tangent handedness and material indices
// through the disk path. A second writer must leave a live regional file intact.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "attributes.hlod")
    files.names.add("attributes.hlod")
    var scene = texturedSquares(2, {})
    scope
    {
        let source = ref scene.meshes[1].primitives[0]
        source.texCoordSets.resize(3)
        for _ in 4
        {
            source.tangents.add({1, 0, 0, -1})
            source.colors.add({0.25, 0.5, 1, 1})
            source.texCoordSets[2].add({0.75, 0.5})
        }
    }

    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createTranslation({4, 0, 0})})
    let blocks = expect scene.buildHlodLevel(leaves, 32, ratio: 1, storagePath: path.toString())
    requireError(try scene.buildHlodLevel(leaves, 32, storagePath: path.toString()))
    Swag.require(scene.meshes.count == 3)
    let mesh = expect scene.buildHlod(blocks[0].placements.toSlice(), ratio: 1)
    Swag.require(mesh.primitives.count == 2 and mesh.primitives[1].material == 0)
    let part = ref mesh.primitives[0]
    Swag.require(part.material == 1 and part.texCoordSets.count == 3 and part.texCoordSets[1].isEmpty())
    Swag.require(part.texCoordSets[2][1].x == 0.75 and part.colors[0].y == 0.5)
    Swag.require(part.tangents[3].w == -1 and part.normals[2].z == 1)
}

// A region can join an active catalog without disturbing an existing placement.
// It uses the original material bindings and holds its image only while requested.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "mount.hlod")
    files.names.add("mount.hlod")
    var catalog = texturedSquares(1, {})
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    discard expect catalog.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString())
    var region = expect HlodRegion.open(path.toString(), 128)
    let image  = writeLevelsFile()
    defer catch File.delete(image.toString())
    var scene = texturedSquares(1, {})
    addImageFile(ref scene, image)
    var world: RenderWorld
    world.extract(ref scene)
    let original        = world.instanceOf(0)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false})
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    requireError(try cells.mountHlod(ref region))
    Swag.require(world.meshBoxes.count == 1)
    expect cells.setGridOrigin({}, 128)
    let blocks = expect cells.mountHlod(ref region)
    Swag.require(blocks[0].placements[0].mesh == 1 and world.contains(original))
    Swag.require(renderer.meshStreamingStats().active == 0 and renderer.imageStreamingStats().active == 0)
    requireError(try cells.mountHlod(ref region))
    Swag.require(world.meshBoxes.count == 2)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    expect renderer.render(ref world, camera, target, {})
    let baseMeshBytes = renderer.meshStreamingStats().residentBytes
    expect cells.prefetchHlod(5, ref blocks[0])
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1 and renderer.imageStreamingStats().drawable == 1)
    Swag.require(cells.isReady(5) and world.contains(original))
    cells.remove(5)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().resident == 0, expectedMeshBytes: ref baseMeshBytes, waitForLoader: false)
}

// Four aligned siblings occupy a complete negative quadrant. A repeated
// origin must still fail when unrelated cells separate the two occurrences.
#test
{
    var scene = texturedSquares(1, {})
    let origins: [6] WorldCell = [{-1, -1}, {2, 0}, {-2, -2}, {-1, -2}, {-2, -1}, {-1, -1}]
    var leaves:  [6] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin = origins[index]
        leaf.placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    }

    requireError(try scene.buildHlodLevel(leaves, 128, ratio: 1, cook: {enabled: false}))
    Swag.require(scene.meshes.count == 1)
    let parents = expect scene.buildHlodLevel(leaves[0 until 5], 128, ratio: 1, cook: {enabled: false})
    let expected: [4] u64 = [0, 2, 3, 4]
    Swag.require(parents.count == 2 and parents[0].children.toSlice() == expected)
}

// A fresh export and an independent reopen must give the same nodes and
// geometry ranges, including shared layouts and multi-material meshes.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "descriptors.hlod")
    files.names.add("descriptors.hlod")
    let cache = cookDirectory()
    defer catch Directory.delete(cache, true)
    var scene = texturedSquares(2, {})
    var leaves:  [4] HlodCell
    let origins: [4] WorldCell = [{-1, -1}, {2, 0}, {-2, -2}, {6, 0}]
    for ref leaf, index in leaves
    {
        leaf.origin = origins[index]
        leaf.placements.add(StreamCellPlacement{cast(u32, index == 2 ? 1 : 0), Matrix4x4.createIdentity()})
    }

    let built  = expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {directory: cache})
    var other  = texturedSquares(2, {})
    let opened = expect other.loadHlodLevel(path.toString(), 128)
    Swag.require(built.count == 3 and opened.count == built.count)
    Swag.require(scene.meshes.count == 4 and other.meshes.count == scene.meshes.count)
    Swag.require(built[1].placements[0].mesh == built[2].placements[0].mesh)
    for ref node, index in built
    {
        let copy = ref opened[index]
        Swag.require(node.level == copy.level and node.origin.id() == copy.origin.id())
        Swag.require(node.children.toSlice() == copy.children.toSlice())
        let mesh = node.placements[0].mesh
        Swag.require(mesh == copy.placements[0].mesh)
        let parts = ref scene.meshes[mesh].primitives
        Swag.require(parts.count == other.meshes[mesh].primitives.count)
        for ref part, number in parts
        {
            let loaded = ref other.meshes[mesh].primitives[number]
            Swag.require(part.positions.isEmpty() and part.material == loaded.material)
            Swag.require(part.deferred.hlodDigest == loaded.deferred.hlodDigest)
            let range    = ref part.deferred.ranges[0]
            let reopened = ref loaded.deferred.ranges[0]
            Swag.require(range.path.toString() == path.toString() and
                         range.offset == reopened.offset and
                         range.size == reopened.size)
        }
    }
}

// Uneven material counts should not round every descriptor array up to the
// next power of two. Exercise both ends of the UV mask on the final range.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "material-counts.hlod")
    files.names.add("material-counts.hlod")
    var scene = texturedSquares(9, {})
    let sets  = ref scene.meshes[8].primitives[0].texCoordSets
    sets.resize(29)
    for _ in 4
    {
        (deref sets)[28].add({0.25, 0.75})
    }

    let counts: [3] u64 = [3, 5, 9]
    var leaves: [3] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin.x = cast(s32, index * 2)
        for material in counts[index]
        {
            leaf.placements.add(StreamCellPlacement{cast(u32, material), Matrix4x4.createIdentity()})
        }
    }

    let built  = expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {enabled: false})
    let region = expect HlodRegion.open(path.toString(), 128)
    Swag.require(built.count == counts.count and region.nodes.count == counts.count)
    for count, index in counts
    {
        let fresh  = ref scene.meshes[built[index].placements[0].mesh].primitives
        let opened = ref region.catalog.meshes[region.nodes[index].placements[0].mesh].primitives
        Swag.require(fresh.count == count and fresh.capacity == count)
        Swag.require(opened.count == count and opened.capacity == count)
        for ref part, material in deref opened
        {
            Swag.require(part.material == material and part.positions.isEmpty())
            Swag.require(part.deferred.ranges[0].offset == (deref fresh)[material].deferred.ranges[0].offset)
        }
    }

    let proxy = expect region.catalog.buildHlod(region.nodes[2].placements.toSlice(), ratio: 1, cook: {enabled: false})
    let last  = ref proxy.primitives[8]
    Swag.require(last.material == 8 and last.texCoordSets.count == 29)
    Swag.require(last.texCoordSets[0].count == 4 and last.texCoordSets[27].isEmpty())
    Swag.require(last.texCoordSets[28].count == 4 and last.texCoordSets[28][0].y == 0.75)
}

// Mounting another region grows the renderer tables while a request from
// the first region still owns its file descriptor and primitive index.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "successive.hlod")
    files.names.add("successive.hlod")
    var scene = texturedSquares(1, {})
    let image = writeLevelsFile()
    defer catch File.delete(image.toString())
    addImageFile(ref scene, image)
    var world: RenderWorld
    world.extract(ref scene)
    let original        = world.instanceOf(0)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.setGridOrigin({}, 128)
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    expect renderer.render(ref world, camera, target, {})
    let baseMeshBytes = renderer.meshStreamingStats().residentBytes

    var leaves: [37] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin.x = cast(s32, index * 2)
        let transform = Matrix4x4.createTranslation({cast(f32, index), 0, 0})
        leaf.placements.add(StreamCellPlacement{0, transform})
    }

    discard expect scene.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {enabled: false})
    var first     = expect HlodRegion.open(path.toString(), 128)
    var second    = expect HlodRegion.open(path.toString(), 128)
    let ranges    = first.catalog.meshes[0].primitives[0].deferred.ranges.storage()
    let tail      = second.catalog.meshes[36].primitives[0].deferred.ranges.storage()
    let left      = expect cells.mountHlod(ref first)
    let streaming = unwrap renderer.meshStreaming
    Swag.require(renderer.primitives.capacity == 38 and streaming.meshes.capacity == 37)
    Swag.require(not renderer.meshStreamingStats().active)
    let file = streaming.meshes[0].file
    expect cells.prefetchHlod(5, ref left[0])
    let right = expect cells.mountHlod(ref second)
    Swag.require(not first.catalog.meshes.capacity and not second.catalog.meshes.capacity)
    Swag.require(world.contains(original) and world.meshBoxes.count == 75)
    Swag.require(left[0].placements[0].mesh == 1 and right[0].placements[0].mesh == 38)
    Swag.require(streaming.meshes.count == 74 and streaming.meshes[0].file == file)
    Swag.require(streaming.byPrimitive[1] == 0 and streaming.byPrimitive[74] == 73)
    Swag.require((unwrap streaming.meshes[0].file).ranges.storage() == ranges)
    Swag.require((unwrap streaming.meshes[73].file).ranges.storage() == tail)
    Swag.require(renderer.meshStreamingStats().active == 1)

    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().resident == 1 and renderer.imageStreamingStats().drawable == 1)
    Swag.require(cells.isReady(5))
    cells.remove(5)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => renderer.imageStreamingStats().resident == 0, expectedMeshBytes: ref baseMeshBytes)
}

// A late material mismatch must not take the ranges of earlier primitives.
// The same region can then transfer all its ranges to a compatible world.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "retry-material.hlod")
    files.names.add("retry-material.hlod")
    var catalog = texturedSquares(2, {})
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    leaves[0].placements.add(StreamCellPlacement{1, Matrix4x4.createIdentity()})
    discard expect catalog.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {enabled: false})
    var region = expect HlodRegion.open(path.toString(), 128)
    let first  = region.catalog.meshes[0].primitives[0].deferred.ranges.storage()
    let last   = region.catalog.meshes[0].primitives[1].deferred.ranges.storage()
    let image  = writeLevelsFile()
    defer catch File.delete(image.toString())
    for pass in 2
    {
        var scene = texturedSquares(1, {})
        scene.materials.resize(pass + 1)
        addImageFile(ref scene, image)
        var world: RenderWorld
        world.extract(ref scene)
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        var cells = expect WorldStreaming.create(ref renderer, ref world)
        expect cells.setGridOrigin({}, 128)
        if not pass
        {
            requireError(try cells.mountHlod(ref region))
            Swag.require(world.meshBoxes.count == 1 and renderer.primitives.count == 1)
            Swag.require(region.nodes.count == 1 and region.catalog.meshes[0].primitives[0].deferred.ranges.storage() == first)
            Swag.require(region.catalog.meshes[0].primitives[1].deferred.ranges.storage() == last)
            continue
        }

        let nodes     = expect cells.mountHlod(ref region)
        let streaming = unwrap renderer.meshStreaming
        Swag.require(nodes.count == 1 and region.nodes.isEmpty() and streaming.meshes.count == 2)
        Swag.require((unwrap streaming.meshes[0].file).ranges.storage() == first)
        Swag.require((unwrap streaming.meshes[1].file).ranges.storage() == last)
        Swag.require(renderer.primitives[2].material == 1 and not renderer.meshStreamingStats().active)
    }
}

// Two material groups per mesh, with the last node sharing the first mesh.
// Interleave registrations so the local indices cannot use a single base offset.
#test
{
    var files = documentFiles()
    let path  = Path.combine(files.directory, "progress.hlod")
    files.names.add("progress.hlod")
    var catalog = texturedSquares(2, {})
    var leaves: [4] HlodCell
    for ref leaf, index in leaves
    {
        leaf.origin.x = cast(s32, index * 2)
        let transform = Matrix4x4.createTranslation({0, cast(f32, index % 3), 0})
        leaf.placements.add(StreamCellPlacement{0, transform})
        leaf.placements.add(StreamCellPlacement{1, transform})
    }

    discard expect catalog.buildHlodLevel(leaves, 128, ratio: 1, storagePath: path.toString(), cook: {enabled: false})
    var scene = texturedSquares(1, {})
    scene.materials.resize(512)
    var world: RenderWorld
    world.extract(ref scene)
    let original        = world.instanceOf(0)
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.emissiveLights = true
    expect renderer.upload(ref scene)
    var cells = expect WorldStreaming.create(ref renderer, ref world)
    expect cells.setGridOrigin({}, 128)
    expect cells.reserveHlod(6, 12)
    let capacity = renderer.primitives.capacity
    let eligibilityCapacity = renderer.cullPrimitives.capacity
    let traced   = renderer.rayScene.primitives.capacity
    Swag.require(renderer.rayScene.uploaded and traced >= 13)
    var a = expect HlodRegion.open(path.toString(), 128)
    var b = expect HlodRegion.open(path.toString(), 128)
    Swag.require(a.remainingMeshes() == 3 and a.remainingPrimitives() == 6 and a.remainingNodes() == 4)
    requireError(try cells.mountHlodStep(ref a, {0, 1, 0}))
    Swag.require(world.meshBoxes.count == 1)
    let table = renderer.rayScene.materialArray.buffer.id
    let firstWrite = device.bufferWrites.count
    let first = expect cells.mountHlodStep(ref a, {1, 1, 0})
    Swag.require(first.isEmpty() and a.remainingPrimitives() == 4 and a.remainingNodes() == 4)
    Swag.require(renderer.cullPrimitives.toSlice() == [true, false, false] and renderer.cullMeshes.toSlice() == [true, false],
                 "partial HLOD mount did not extend the culling catalog")

    // Advancing streaming after a geometry-only step should leave the traced material buffer alone.
    expect renderer.publishStreaming(renderer.profiler(), false)
    var materialBytes = 0_u64
    for write in device.bufferWrites.toSlice()[firstWrite to] where write.buffer == table
    {
        materialBytes += write.size
    }

    Swag.require(materialBytes == 0, Format.toString("a geometry-only mount wrote % traced material bytes", materialBytes))
    scope
    {
        var other = expect WorldStreaming.create(ref renderer, ref world)
        expect other.setGridOrigin({}, 128)
        requireError(try other.mountHlod(ref a))
        Swag.require(a.remainingMeshes() == 2 and world.meshBoxes.count == 2)
    }

    let second = expect cells.mountHlodStep(ref b, {3, 1, 0})
    Swag.require(second.isEmpty() and b.remainingMeshes() == 2)
    let resolving = expect cells.mountHlodStep(ref a, {4, 1, 0})
    Swag.require(resolving.isEmpty() and not a.remainingMeshes() and a.remainingNodes() == 3)
    let right = expect cells.mountHlod(ref b)
    Swag.require(right.count == 4 and right[0].placements[0].mesh == 2 and right[1].placements[0].mesh == 5)
    let pending = expect cells.mountHlodStep(ref a, {1, 2, 0})
    Swag.require(pending.isEmpty() and a.remainingNodes() == 1)
    let left = expect cells.mountHlodStep(ref a)
    Swag.require(left.count == 4 and not a.remainingNodes() and not a.remainingMeshes())
    Swag.require(left[0].placements[0].mesh == 1 and left[1].placements[0].mesh == 3)
    Swag.require(left[2].placements[0].mesh == 4 and left[3].placements[0].mesh == 1)
    Swag.require(renderer.primitives.capacity == capacity and renderer.primitives.count == 13)
    Swag.require(renderer.cullPrimitives.capacity == eligibilityCapacity and renderer.cullPrimitives.count == 13)
    Swag.require(renderer.cullMeshes.count == 7)
    for eligible in renderer.cullPrimitives.toSlice()[1 until 13]
    {
        Swag.require(not eligible)
    }
    Swag.require(renderer.rayScene.primitives.capacity == traced and renderer.rayScene.primitives.count == 13)
    Swag.require(world.contains(original) and not renderer.meshStreamingStats().active)
}

// The descriptors of a level written or opened by a relative path still find its file once the
// current directory has changed.
#test
{
    if Swag.jit()
    {
        return
    }

    var files = documentFiles()
    files.names.add("relative.hlod")
    let previous = expect Directory.currentPath()
    var scene    = texturedSquares(1, {})
    var leaves: [1] HlodCell
    leaves[0].placements.add(StreamCellPlacement{0, Matrix4x4.createIdentity()})
    var written, opened: Array!{HlodCell}
    scope
    {
        defer expect Directory.setCurrentPath(previous)
        expect Directory.setCurrentPath(files.directory)
        written = expect scene.buildHlodLevel(leaves, 32, ratio: 1, storagePath: "relative.hlod")
        opened  = expect scene.loadHlodLevel("relative.hlod", 32)
    }

    Swag.require(not File.exists("relative.hlod"), "the test needs a directory without the level")
    let source = expect scene.buildHlod(leaves[0].placements.toSlice(), ratio: 1)
    for level in [ref written, ref opened]
    {
        let placements = level[0].placements.toSlice()
        for range in scene.meshes[placements[0].mesh].primitives[0].deferred.ranges
        {
            Swag.require(Path.isRooted(range.path))
        }

        let read = expect scene.buildHlod(placements, ratio: 1)
        Swag.require(read.primitives[0].positions.toSlice() == source.primitives[0].positions.toSlice())
    }
}
