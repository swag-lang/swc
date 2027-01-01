#global private

using Core, Core.Math

// One pinned corner must not lock the entire sheet. The remaining rim
// widens without crossing the primitive bounds or reversing the face.
#test
{
    var points: [6] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {3, 0, 0}, {4, 0, 0}, {3, 1, 0}]
    let indices: [6] u32 = [0, 1, 2, 3, 4, 5]
    let locked: [6] bool = [false, false, false, true, false, false]
    let extent = Bounds{min: {0, 0, 0}, max: {4, 3, 0}}
    let moved = MeshPageCook.preserveArea(points, 5, indices, indices, locked, 0.25, extent)
    Swag.require(moved > 0 and moved <= 0.25 and points[0] == Vector3.Zero)
    Swag.require(points[1].x > 1 and points[2].y > 1)
    Swag.require(points[3] == Vector3{3, 0, 0} and points[4] == Vector3{4, 0, 0} and points[5].y > 1)
    Swag.require((points[4] - points[3]).cross(points[5] - points[3]).z > 0)
    Swag.require(MeshPageCook.preserveArea(points, 2, indices, indices, locked, 10, extent) == 0)
    let tetrahedron: [12] u32 = [0, 1, 2, 0, 3, 1, 0, 2, 3, 1, 3, 2]
    points[3] = {0, 0, 1}
    var free: [6] bool
    Swag.require(MeshPageCook.preserveArea(points, 50, tetrahedron, indices, free, 10, extent) == 0)
}

// Coincident wedges must move together even when they use different UVs.
#test
{
    var points: [6] Vector3 = [{0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}]
    let indices: [6] u32 = [0, 1, 2, 3, 4, 5]
    let canonical: [6] u32 = [0, 1, 2, 1, 4, 2]
    var locked: [6] bool
    let extent = Bounds{min: {-1, -1, 0}, max: {2, 2, 0}}
    let moved = MeshPageCook.preserveArea(points, 4, indices, canonical, locked, 1, extent)
    Swag.require(moved > 0 and points[1] == points[3] and points[2] == points[5])
    let area = (points[1] - points[0]).cross(points[2] - points[0]).z
    Swag.require(Math.abs(area - 2) < 0.0001)
}

#test
{
    var leaf = Material{metallic: 0, alphaMode: .Mask, diffuseTransmission: {factor: 1, model: .TwoSidedFoliage}}
    Swag.require(not filtersLight(ref leaf) and not castsNoShadow(ref leaf))
    leaf.diffuseTransmission.model = .Split
    Swag.require(filtersLight(ref leaf))
}

// Shared cells choose the outer sample. Discard collapsed faces and cyclic
// duplicates but preserve an explicitly reversed triangle.
#test
{
    var vertices: [4] Vertex
    vertices[0].position = {-1, -1, 0}
    vertices[1].position = {1, -1, 0}
    vertices[2].position = {0, 1, 0}
    vertices[3].position = {-0.75, -1, 0}
    let indices: [12] u32 = [3, 1, 2, 1, 2, 0, 3, 0, 2, 2, 1, 0]
    let proxy = DistantMesh.build(GeometryView{vertices: vertices, indices: indices}, {})
    let finer = DistantMesh.build(GeometryView{vertices: vertices, indices: indices}, {}, 10)
    Swag.require(finer.error == 0 and finer.indices.count == indices.count)
    let expected: [6] u32 = [0, 1, 2, 2, 1, 0]
    Swag.require(proxy.error == 0.25 and proxy.indices.count == expected.count)
    for index, i in proxy.indices
    {
        Swag.require(index == expected[i])
    }
}

// Adds the edges of `geometry` to `edges`, its vertices named by position in `vertices`, so that
// an edge two clusters share counts twice.
func countLevelEdges(geometry: GeometryView, vertices: *HashTable!{#type [3] u32, u32}, edges: *HashTable!{u64, u32})
{
    var remap: Array!{u32}
    for vertex in geometry.vertices
    {
        let p            = vertex.position
        let key: [3] u32 = [cast #bit (u32, p.x), cast #bit (u32, p.y), cast #bit (u32, p.z)]
        let found        = vertices.findOrAdd(key)
        if not found.value
        {
            found.value = cast(u32, vertices.count)
        }

        remap.add(found.value)
    }

    for triangle in geometry.indices.count / 3
    {
        for corner in 3_u32
        {
            let a = remap[geometry.indices[triangle * 3 + corner]]
            let b = remap[geometry.indices[triangle * 3 + (corner + 1) % 3]]
            edges.findOrAdd((cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)).value += 1
        }
    }
}

func addQuad(shape: *Primitive, a, b, c, d: u32, flip: bool)
{
    let forward:  [6] u32 = [a, b, c, a, c, d]
    let backward: [6] u32 = [a, c, b, a, d, c]
    shape.indices.add(flip ? forward : backward)
}

// A closed tube of two walls. A group of its clusters holds many pieces cut out of both walls, which
// go on in the groups around: none is a leaf, and every level stays closed.
#test
{
    const Around = 256_u32
    const Along  = 128_u32
    var shape: Primitive
    for wall in 2_u32
    {
        for row in Along + 1
        {
            for column in Around
            {
                let angle  = cast(f32, column) * Math.ConstF32.Pi * 2 / cast(f32, Around)
                let radius = wall ? 0.09_f32 : 0.1
                shape.positions.add({Math.cos(angle) * radius, cast(f32, row) / cast(f32, Along) * 0.6, Math.sin(angle) * radius})
            }
        }
    }

    const Inner = Around * (Along + 1)
    const Top   = Along * Around
    for column in Around
    {
        let next = (column + 1) % Around
        for wall in 2_u32
        {
            for row in Along
            {
                let first = wall * Inner + row * Around
                addQuad(ref shape, first + column, first + next, first + Around + next, first + Around + column, wall == 0)
            }
        }

        addQuad(ref shape, column, next, Inner + next, Inner + column, false)
        addQuad(ref shape, Top + column, Top + next, Inner + Top + next, Inner + Top + column, true)
    }

    let streams = GeometryStreams.build(ref shape)
    let dag     = MeshPageCook.build(ref shape, geometryHead(ref shape, streams), streams.view(shape.indices.toSlice()))
    let cooked  = expect ClusterLevel.cook(dag)
    Swag.require(cooked.levels.count >= 3)
    for level in cooked.levels
    {
        let merged = expect geometryOf(level.toSlice())
        var vertices: HashTable!{#type [3] u32, u32}
        var edges:    HashTable!{u64, u32}
        countLevelEdges(merged.view, ref vertices, ref edges)
        for _, count in edges
        {
            Swag.require(count == 2, "a level opens a closed surface")
        }
    }
}

// The levels of detail of a hierarchy are fixed cuts of it: the original surface, then cuts of
// fewer triangles and no smaller error down to the children of the root, each watertight with
// the border of the surface. Cooked in memory, each level is the merge of the clusters its cut
// draws; read back from the pack, the hierarchy gives the same levels.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]

    let streams = GeometryStreams.build(shape)
    let dag     = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    let levels  = ClusterLevel.levelsOf(dag.groups.toSlice(), dag.clusters.toSlice())
    Swag.require(levels.count >= 3 and levels.count <= MeshCook.MaxLevels)
    Swag.require(levels[0].threshold == ClusterLevel.Original and levels[0].error == 0)
    Swag.require(levels[0].indexCount == shape.indices.count)

    let root        = dag.groups.back()
    var rootIndices = 0_u64
    for cluster in dag.clusters.toSlice()[root.firstChild until root.firstChild + root.childCount]
    {
        rootIndices += cluster.indexCount
    }

    Swag.require(levels.back().indexCount == rootIndices)

    // The edges the original surface leaves open are the border every level keeps.
    var vertices: HashTable!{#type [3] u32, u32}
    var border:   HashTable!{u64, u32}
    var drawn:    Array!{u32}
    let cooked = expect ClusterLevel.cook(dag)
    Swag.require(cooked.levels.count == levels.count)
    for level, number in levels
    {
        if number
        {
            Swag.require(level.indexCount < levels[number - 1].indexCount, "a level is not coarser than the one before")
            Swag.require(level.error >= levels[number - 1].error, "a coarser level has a smaller error")
        }

        drawn.clear()
        ClusterLevel.clustersOf(dag.groups.toSlice(), dag.clusters.toSlice(), level.threshold, ref drawn)
        var indices, bytes = 0_u64
        for cluster in drawn
        {
            indices += dag.clusters[cluster].indexCount
            bytes   += dag.clusters[cluster].bytes
        }

        Swag.require(indices == level.indexCount and bytes == level.bytes)

        // The merged level holds the triangles of its clusters, over a surface without a crack.
        let merged = expect geometryOf(cooked.levels[number].toSlice())
        Swag.require(merged.view.indices.count == level.indexCount)
        Swag.require(cooked.infos[number].indexCount == level.indexCount and cooked.infos[number].error == level.error)
        var edges: HashTable!{u64, u32}
        countLevelEdges(merged.view, ref vertices, ref edges)
        if number == 0
        {
            for edge, count in edges where count == 1
            {
                border.add(edge, 1)
            }

            Swag.require(border.count > 0)
            continue
        }

        for edge, count in edges
        {
            Swag.require(count <= 2, "a level draws a surface twice")
            Swag.require(count == 2 or border.tryFind(edge) != null, "a level opened a crack")
        }

        for edge, _ in border
        {
            let found = edges.tryFind(edge)
            Swag.require(found and found.value == 1, "a level moved the border of the surface")
        }
    }

    // The hierarchy read back from its pack gives the same levels.
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 1)
    MeshPageCook.writeDag(ref writer, dag)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let read  = readMeshClusters(ref index, cast(u32, shape.indices.count))
    let again = ClusterLevel.levelsOf(read.groups.toSlice(), read.clusters.toSlice())
    Swag.require(again.count == levels.count)
    for level, number in again
    {
        let expected = levels[number]
        Swag.require(level.threshold == expected.threshold and level.error == expected.error)
        Swag.require(level.indexCount == expected.indexCount and level.bytes == expected.bytes)
    }
}

// Clusters of different vertex streams do not merge into one level.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 28, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]

    let streams = GeometryStreams.build(shape)
    let dag     = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    var other: Array!{u8}
    other.add(dag.parts[1].toSlice())
    var head: ClusterPageHead
    Memory.copy(ref head, other.storage(), #sizeof(ClusterPageHead))
    head.layout ^= ClusterPage.FlatNormals
    Memory.copy(other.storage(), ref head, #sizeof(ClusterPageHead))
    discard expect ClusterPage.decode(other.toSlice())

    let parts:  [2] [..] const u8 = [dag.parts[0].toSlice(), other.toSlice()]
    var output: Array!{u8}
    requireError(try ClusterLevel.merge(ref output, parts))
}

// Cooks the hierarchy of `shape` in memory and requires that its levels are cuts of it, finest
// first, the first the whole primitive, each merged into one geometry of its triangles.
func requireClusterLevels(shape: *const Primitive)
{
    let streams = GeometryStreams.build(shape)
    let dag     = MeshPageCook.build(shape, geometryHead(shape, streams), streams.view(shape.indices.toSlice()))
    let levels  = ClusterLevel.levelsOf(dag.groups.toSlice(), dag.clusters.toSlice())
    Swag.require(levels.count >= 1 and levels.count <= MeshCook.MaxLevels)
    Swag.require(levels[0].threshold == ClusterLevel.Original and levels[0].indexCount == shape.indices.count)
    for level, number in levels where number
    {
        Swag.require(level.indexCount < levels[number - 1].indexCount, "a level is not coarser than the one before")
        Swag.require(level.error >= levels[number - 1].error and Math.isFinite(level.error))
    }

    let cooked = expect ClusterLevel.cook(dag)
    Swag.require(cooked.levels.count == levels.count)
    for level, number in levels
    {
        let merged = expect geometryOf(cooked.levels[number].toSlice())
        Swag.require(merged.view.indices.count == level.indexCount)
    }
}

// A primitive of one triangle under, exactly at, and one over the triangles of one group of
// clusters cooks a hierarchy whose levels hold every triangle, the last cluster partly filled.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 28, 0.025)
    for triangles in [MeshPageCook.MinTriangles - 1, MeshPageCook.MinTriangles, MeshPageCook.MinTriangles + 1]
    {
        var scene = expect Scene.load(path.toString())
        let shape = ref scene.meshes[0].primitives[0]
        shape.indices.resize(triangles * 3)
        requireClusterLevels(shape)
    }
}

// A surface whose triangles have no area, every vertex at one point or on one line, cooks a
// hierarchy of finite errors as a surface with area does, and so does one with a band of them.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 28, 0.025)
    for shapeKind in 3
    {
        var scene = expect Scene.load(path.toString())
        let shape = ref scene.meshes[0].primitives[0]
        for ref position, index in shape.positions
        {
            switch shapeKind
            {
            case 0:
                deref position = {0, 0, 0}

            case 1:
                deref position = {position.x, 0, 0}

            default:
                if index % 29 < 10
                {
                    deref position = {-1, 0, position.z}
                }
            }
        }

        Swag.require(MeshPageCook.supports(shape))
        requireClusterLevels(shape)
    }
}

// Reports whether the first streamed primitive of `renderer` is resident, and read its hierarchy
// when it cooks one.
func levelsSettled(renderer: *Renderer)->bool
{
    let mesh = ref (unwrap renderer.meshStreaming).meshes[0]
    return renderer.meshStreamingStats().resident == 1 and mesh.cook.paged != mesh.clusters.isEmpty()
}

// A static opaque primitive of one group of clusters cooks a hierarchy, and its pack holds the
// hierarchy alone: its levels of detail are cuts of it, read from the clusters they draw by a
// second renderer. A primitive just below keeps the classic levels, one triangle below included.
#test
{
    let cases: [4] struct {cells: u32, triangles: u32} = [{27, 0}, {28, 1535}, {28, 1536}, {28, 0}]
    for shape in cases
    {
        let cells     = shape.cells
        let triangles = shape.triangles ? shape.triangles : cells * cells * 2
        var files     = documentFiles()
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        let path  = writeWavesDocument(ref files, cells, 0.025, shape.triangles)
        var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
        var world: RenderWorld
        world.extract(ref scene)

        let paged = scene.meshes[0].primitives[0].deferred.indexCount / 3 >= MeshPageCook.MinTriangles
        Swag.require(paged == (triangles >= 1536))

        var device: RecordingDevice
        let gpu:    IDevice = ref device
        let target = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(target)
        var near: OrbitCamera
        near.fit(scene.bounds())
        var far = near
        far.distance    = 2000
        far.sceneRadius = 2000

        for _ in 2
        {
            var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
            renderer.settings.shadows.enabled = false
            renderer.setMeshLevelFade(0)
            expect renderer.upload(ref scene)
            let streaming = unwrap renderer.meshStreaming
            drawMeshesUntil(ref renderer, ref world, far, target, ref levelsSettled)
            let mesh  = ref streaming.meshes[0]
            let pack  = expect File.readAllBytes(renderer.cookCache!.localPath(MeshCook.cooker(), mesh.cook.key).toString())
            let index = expect Streaming.Pack.Index.parse(pack.toSlice())
            let stats = renderer.meshStreamingStats()
            Swag.require(stats.failed == 0 and stats.levels >= 2 and stats.drawnTriangles > 0)
            Swag.require(mesh.cuts == paged and streaming.hasClusters == paged)
            Swag.require((index.find(MeshCook.Resource) == Streaming.Pack.NoResource) == paged, "a paged pack holds classic levels")
            Swag.require((index.find(MeshPageCook.Resource) != Streaming.Pack.NoResource) == paged)
            Swag.require(mesh.levels[0].indexCount == scene.meshes[0].primitives[0].deferred.indexCount)

            // Without error allowed, the finest level, read from its pack on the second run.
            renderer.setMeshLevelError(0)
            drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
            expect renderer.render(ref world, near, target, {0, 0, 0, 1})
            let finest = renderer.meshStreamingStats()
            Swag.require(finest.failed == 0 and finest.drawnTriangles == triangles)
        }
    }
}

// Draw from afar, then move close enough to ask for the original geometry. A shared
// tier supplies the packed detail. Without a pack, the renderer recovers it from the source.
func requireDetailUpClose(sharedOnly: bool)
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 48, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var near: OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance    = 2000
    far.sceneRadius = 2000

    var backing: String
    scope
    {
        var cook = CookOptions{directory: directory, localBudget: 1}
        if sharedOnly
        {
            cook = CookOptions{shared: directory, sharedAccess: .Read, copyShared: false}
        }

        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: cook})
        renderer.settings.shadows.enabled = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        drawMeshesUntil(ref renderer, ref world, far, target, func(r: *Renderer)->bool => r.meshStreamingStats().resident == 1)

        let mesh = ref renderer.meshStreaming!.meshes[0]
        if sharedOnly
        {
            Swag.require(mesh.cuts and not mesh.packless and not mesh.clusters.isEmpty())
            backing = mesh.cookPath
            Swag.require(File.exists(backing))
            Swag.require(not File.exists(Path.combine(directory, Cook.Cache.fileName(MeshCook.cooker(), mesh.cook.key))))
        }
        else
        {
            Swag.require(mesh.packless and not mesh.limitedCook)
        }

        Swag.require(mesh.resident > 0, "the first frame did not use a coarse level")
        let cache = unwrap renderer.cookCache
        let before = cache.stats()
        renderer.setMeshLevelError(0)
        drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
        let stats = renderer.meshStreamingStats()
        Swag.require(stats.failed == 0 and stats.drawnTriangles == 48 * 48 * 2)
        if not sharedOnly
        {
            let after = cache.stats()
            Swag.require(after.localCacheFull == before.localCacheFull and after.published == before.published,
                         "recovering detail in memory attempted to publish a pack")
        }
    }

    if sharedOnly
    {
        Swag.require(not File.exists(backing))
    }
}

// A read-only shared miss still needs a backing pack for its cuts.
#test
{
    requireDetailUpClose(sharedOnly: true)
}

// A cache without room for the pack can recover close-up detail in memory.
#test
{
    requireDetailUpClose(sharedOnly: false)
}

// A pack at the path of a paged primitive that cannot serve it is cooked again, once: one the
// cook of another key wrote, one of the right key without a hierarchy, and one that does not
// parse. The renderer reads the pack it publishes in its place, though its file source opened
// the damaged one, and streams the primitive by cluster from it without cooking again.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 28, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var near: OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance    = 2000
    far.sceneRadius = 2000

    var packPath: String
    var key:      u64
    for damage in 4
    {
        switch damage
        {
        case 1:
            var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), key ^ 1)
            writer.add(cast(u32, CookedSection.MeshBuffers), MeshCook.Resource, [], [])
            let bytes = writer.finish()
            expect File.writeAllBytes(packPath.toString(), bytes.toSlice())

        case 2:
            var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), key)
            let bytes  = writer.finish()
            expect File.writeAllBytes(packPath.toString(), bytes.toSlice())

        case 3:
            let bytes: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
            expect File.writeAllBytes(packPath.toString(), bytes)

        default:
            break
        }

        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        renderer.settings.shadows.enabled = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        drawMeshesUntil(ref renderer, ref world, far, target, ref levelsSettled)
        let mesh = ref streaming.meshes[0]
        packPath = renderer.cookCache!.localPath(MeshCook.cooker(), mesh.cook.key)
        key      = mesh.cook.key.value64()
        Swag.require(mesh.cuts and streaming.hasClusters, "the primitive does not stream its clusters from the pack published")

        let pack  = expect File.readAllBytes(packPath.toString())
        let index = expect Streaming.Pack.Index.parse(pack.toSlice())
        Swag.require(index.key == key and index.find(MeshPageCook.Resource) != Streaming.Pack.NoResource, "the damaged pack stays")

        renderer.setMeshLevelError(0)
        drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
        for _ in 8
        {
            expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        }

        // The cache publishes the pack and its manifest when nothing was cooked, the pack alone after.
        let finest    = renderer.meshStreamingStats()
        let published = renderer.cookCache!.stats().published
        Swag.require(finest.failed == 0 and finest.drawnTriangles == 28 * 28 * 2)
        Swag.require(published == (damage ? 1 : 2), "the primitive is not cooked exactly once")
    }
}

// A level read can fail after another consumer has repaired the file it came from. The recovery
// leaves the current file visible throughout the loader batch and publishes a complete pack,
// whether the current file was still valid or was the one that failed.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 27, 0.025)
    let scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    drawMeshesUntil(ref renderer, ref world, camera, target, ref levelsSettled)

    let streaming       = unwrap renderer.meshStreaming
    let cache           = unwrap renderer.cookCache
    let pathInCache     = cache.localPath(MeshCook.cooker(), streaming.meshes[0].cook.key)
    let pack            = pathInCache.toString()
    let valid           = expect File.readAllBytes(pack)
    let damaged: [4] u8 = [0, 1, 2, 3]
    for repaired in [true, false]
    {
        if not repaired
        {
            expect Cook.writeReplacing(pack, damaged)
        }

        let published = cache.stats().published
        let current   = repaired ? valid.toSlice() : damaged[0 until damaged.count]
        streaming.loader.batch(func|streaming, pack, current|()
        {
            streaming.levelsFailed(0)
            let preserved = expect File.readAllBytes(pack)
            Swag.require(preserved.toSlice() == current, "the failed read removed the current pack in the loader batch")
        })

        drawMeshesUntil(ref renderer, ref world, camera, target, ref levelsSettled)
        Swag.require(cache.stats().published == published + 1 and renderer.meshStreamingStats().drawnTriangles > 0)
        let replacement = expect File.readAllBytes(pack)
        Swag.require(replacement.toSlice() == valid.toSlice(), "recovery did not publish the source geometry")
    }

    // Without cooking on demand, a mesh whose level read fails keeps the levels it holds, or draws the geometry of its source
    // when it holds none. Nothing is cooked either way.
    for held in [true, false]
    {
        var uncooked = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0, onDemand: false}})
        uncooked.settings.shadows.enabled = false
        uncooked.setMeshLevelFade(0)
        expect uncooked.upload(ref scene)
        let meshes = unwrap uncooked.meshStreaming
        let mesh   = ref meshes.meshes[0]
        if held
        {
            drawMeshesUntil(ref uncooked, ref world, camera, target, ref levelsSettled)
            Swag.require(mesh.resident < mesh.levels.count and not mesh.whole)
        }

        let resident = mesh.resident
        meshes.loader.batch(func|meshes|()
        {
            meshes.levelsFailed(0)
        })

        drawMeshesUntil(ref uncooked, ref world, camera, target, held ? ref levelsSettled : func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).meshes[0].whole)
        Swag.require(mesh.whole == not held and (not held or mesh.resident == resident))
        Swag.require((unwrap uncooked.cookCache).stats().published == 0 and uncooked.meshStreamingStats().failed == 0)
        Swag.require(uncooked.meshStreamingStats().drawnTriangles > 0)
    }
}

private impl Renderer
{
    mtd publishEarlyPageForTest(streaming: *MeshStreaming, mesh: u32, root: u32) fail
    {
        try .writeMeshCluster(streaming, mesh, root)
    }
}

// A root page may arrive before the first classic level. Its colors and flat normals still
// have to match the deferred primitive, including when a page has a valid but different layout.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 28, 0)
    var json  = String.from(expect File.readAllText(path))
    json.replace("\"NORMAL\": 1", "\"COLOR_0\": 1")
    let colored  = files.write("colored.gltf", json.toSlice())
    let eager    = expect Scene.load(colored.toString())
    let scene    = expect Scene.load(colored.toString(), {deferMeshBuffers: true})
    let source   = ref eager.meshes[0].primitives[0]
    let streams  = GeometryStreams.build(source)
    let geometry = streams.view(source.indices.toSlice())
    Swag.require(geometry.hasColors and geometry.flatNormals)
    let cooked = MeshPageCook.build(source, geometryHead(source, streams), geometry)
    let root   = cooked.groups.back().firstChild
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 0)
    MeshPageCook.writeDag(ref writer, cooked)
    let packed = writer.finish()
    let index  = expect Streaming.Pack.Index.parse(packed.toSlice())

    for mismatch in [false, true]
    {
        var device: RecordingDevice
        var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
        expect renderer.upload(ref scene)
        let streaming = unwrap renderer.meshStreaming
        let mesh      = ref streaming.meshes[0]
        mesh.clusters = readMeshClusters(ref index, cast(u32, source.indices.count))
        Swag.require(not mesh.clusters.isEmpty() and renderer.primitives[0].indexCount == 0)

        var page = cooked.parts[root]
        if mismatch
        {
            var head = expect ClusterPage.check(page.toSlice())
            head.layout &= ~ClusterPage.FlatNormals
            Memory.copy(page.storage(), ref head, #sizeof(ClusterPageHead))
            discard expect ClusterPage.check(page.toSlice())
        }

        let bytes   = page.toSlice()
        let request = streaming.loader.request({decode: func|bytes|(context: *Streaming.DecodeContext)
        {
            context.output.add(bytes)
        }})
        streaming.loader.waitFor(request)
        mesh.clusters.clusters[root].request = request
        expect renderer.publishEarlyPageForTest(streaming, 0, root)
        Swag.require(mesh.clusters.clusters[root].resident == not mismatch and mesh.clustersFailed == mismatch,
                     "the early page must match the deferred vertex layout")

        let early = renderer.primitives[0]
        expect renderer.writeGeometry(0, geometry)
        let classic = renderer.primitives[0]
        Swag.require(early.extraStride == classic.extraStride and early.extraStride == 4 * #sizeof(f32))
        const Layout = ShaderKey.FlatNormalBit | ShaderKey.VertexColorBit
        Swag.require((early.key & Layout) == Layout and (classic.key & Layout) == Layout)
    }
}

// Even a damaged page outside the initial cut must leave the decoded source drawable.
#test
{
    var files   = documentFiles()
    let path    = writeWavesDocument(ref files, 48, 0.025)
    let scene   = expect Scene.load(path.toString())
    let shape   = ref scene.meshes[0].primitives[0]
    let streams = GeometryStreams.build(shape)
    let head    = geometryHead(shape, streams)
    let view    = streams.view(shape.indices.toSlice())
    var dag     = MeshPageCook.build(shape, head, view)
    Swag.require(not dag.parts.isEmpty())
    let groups   = dag.groups.toSlice()
    let clusters = dag.clusters.toSlice()
    let levels   = ClusterLevel.levelsOf(groups, clusters)
    var base, finest: Array!{u32}
    ClusterLevel.clustersOf(groups, clusters, levels.back().threshold, ref base)
    ClusterLevel.clustersOf(groups, clusters, ClusterLevel.Original, ref finest)
    var damaged = false
    for cluster in finest where not Slice.contains(base.toSlice(), cluster)
    {
        dag.parts[cluster].clear()
        damaged = true
        break
    }

    Swag.require(damaged)

    var original: Array!{u8}
    encodeGeometry(ref original, head, view)
    for baseOnly in [false, true]
    {
        var cooked: CookedMesh
        Swag.require(not cookMeshHierarchy(ref cooked, dag, head, view, baseOnly: baseOnly))
        var bytes: Array!{u8}
        appendCookedMesh(ref bytes, cooked, false)
        let delivery = expect cookedLevelsOf(bytes.toSlice())
        Swag.require(not delivery.pagedPack and delivery.parts.count == 1)
        Swag.require(delivery.parts[0] == original.toSlice())
    }
}

// A drawable mesh whose pack is evicted recovers close-up detail in memory.
// A new activation may rebuild the lost pack and load the original surface again.
#test
{
    var files = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = writeWavesDocument(ref files, 48, 0.025)
    let scene = expect Scene.load(path, {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)
    var recorded: RecordingDevice
    let device: IDevice = ref recorded
    let target = expect device.createTarget({width: 64, height: 64})
    defer device.destroyTarget(target)
    var near: OrbitCamera
    near.fit(scene.bounds())
    var far = near
    far.distance = 2000
    far.sceneRadius = 2000

    var activity: ViewActivityLog
    var renderer = expect Renderer.create(device, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.activity = ref activity
    renderer.settings.shadows.enabled = false
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    drawMeshesUntil(ref renderer, ref world, far, target, ref levelsSettled)
    let mesh = ref renderer.meshStreaming!.meshes[0]
    let cache = unwrap renderer.cookCache
    let key = mesh.cook.key
    let pack = cache.localPath(MeshCook.cooker(), key)
    Swag.require(mesh.pack != null and mesh.resident > 0 and mesh.resident < mesh.levels.count)
    let published = cache.stats().published
    let cooks = ref activity.cooks[cast(u32, ViewCook.Meshes)]
    cache.remove(MeshCook.cooker(), key)

    renderer.setMeshLevelError(0)
    drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
    Swag.require(mesh.packless and not mesh.limitedCook and not File.exists(pack))
    Swag.require(renderer.meshStreamingStats().drawnTriangles == 48 * 48 * 2)
    Swag.require(cache.stats().published == published and cooks.failed == 1)
    let cooked = cooks.cooked

    renderer.setMeshStreamingActive(0, false)
    renderer.setMeshStreamingActive(0, true)
    drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
    Swag.require(not mesh.limitedCook and File.exists(pack))
    Swag.require(cache.stats().published == published + 1 and cooks.cooked == cooked + 1)

    renderer.setMeshStreamingActive(0, false)
    Swag.require(mesh.pack != null)
    cache.remove(MeshCook.cooker(), key)
    renderer.setMeshStreamingActive(0, true)
    Swag.require(not mesh.pack and mesh.stage == .Header)
    drawMeshesUntil(ref renderer, ref world, near, target, ref finestMeshReady)
    Swag.require(mesh.pack != null and not mesh.limitedCook and File.exists(pack))
    Swag.require(cache.stats().published == published + 2 and cooks.cooked == cooked + 2)
}
