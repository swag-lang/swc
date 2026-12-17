#global private

using Core, Core.Math, Assets

// Adds the edges of `geometry` to `edges`, its vertices named by position in `vertices`, so that
// an edge two clusters share counts twice.
func countLevelEdges(geometry: GeometryView, vertices: *HashTable!{[3] u32, u32}, edges: *HashTable!{u64, u32})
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
        for corner in 3
        {
            let a = remap[geometry.indices[triangle * 3 + corner]]
            let b = remap[geometry.indices[triangle * 3 + (corner + 1) % 3]]
            edges.findOrAdd((cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)).value += 1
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
    var vertices: HashTable!{[3] u32, u32}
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
    var error:  Swag.Error
    catch ClusterLevel.merge(ref output, parts) into error
    Swag.require(not error.isEmpty())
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
// second renderer. A primitive just below keeps the classic levels.
#test
{
    for cells in [27_u32, 28]
    {
        var files     = documentFiles()
        let directory = cookDirectory()
        defer catch Directory.delete(directory, true)
        let path  = writeWavesDocument(ref files, cells, 0.025)
        var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
        var world: RenderWorld
        world.extract(ref scene)

        let paged = scene.meshes[0].primitives[0].deferred.indexCount / 3 >= MeshPageCook.MinTriangles
        Swag.require(paged == (cells == 28))

        var device: RecordingDevice
        let gpu:    IDevice = ref device
        let target = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(target)
        var near: OrbitCamera
        near.fit(scene.bounds())
        var far = near
        far.distance    = 2000
        far.sceneRadius = 2000

        for 2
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
            drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Renderer)->bool => renderer.meshStreamingStats().residentLevels == renderer.meshStreamingStats().levels)
            expect renderer.render(ref world, near, target, {0, 0, 0, 1})
            let finest = renderer.meshStreamingStats()
            Swag.require(finest.failed == 0 and finest.drawnTriangles == cells * cells * 2)
        }
    }
}
