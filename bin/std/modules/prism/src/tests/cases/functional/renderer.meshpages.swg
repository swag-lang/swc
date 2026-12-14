#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math, Assets

func pageTestCamera()->OrbitCamera => {target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

func cameraDrawsPage(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0

// Counts edges by position so that a region boundary shared by two pages is an interior edge.
func countRegionEdges(geometry: GeometryView, vertices: *HashTable!{[3] u32, u32}, edges: *HashTable!{u64, u32})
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
            let a   = remap[geometry.indices[triangle * 3 + corner]]
            let b   = remap[geometry.indices[triangle * 3 + (corner + 1) % 3]]
            let key = (cast(u64, Math.min(a, b)) << 32) | Math.max(a, b)
            edges.findOrAdd(key).value += 1
        }
    }
}

func checkRegionSeams(mesh: *StreamedMesh)
{
    let pack     = unwrap mesh.pack
    let index    = pack.packIndex()
    var vertices: HashTable!{[3] u32, u32}
    var fineEdges, coarseEdges: HashTable!{u64, u32}
    var reduced  = false
    var resource = Streaming.Pack.NoResource
    var bytes:    Array!{u8}
    for region in mesh.regions
    {
        if resource != region.resource
        {
            resource = region.resource
            bytes    = expect pack.readResource(index.resourceName(resource))
        }

        let fine   = region.levels.back().part
        let coarse = region.levels[0].part
        let a      = expect geometryOf(bytes.toSlice()[fine.offset until fine.offset + fine.size])
        let b      = expect geometryOf(bytes.toSlice()[coarse.offset until coarse.offset + coarse.size])
        reduced = reduced or a.view.indices.count > b.view.indices.count
        countRegionEdges(a.view, ref vertices, ref fineEdges)
        countRegionEdges(b.view, ref vertices, ref coarseEdges)
    }

    Swag.require(reduced)
    for edge, count in fineEdges where count == 1
    {
        let coarse = coarseEdges.tryFind(edge)
        Swag.require(coarse and coarse.value == 1)
    }

    for edge, count in coarseEdges where count == 1
    {
        let fine = fineEdges.tryFind(edge)
        Swag.require(fine and fine.value == 1, "simplifying the regions opened a new boundary")
    }
}

// A dense static primitive chooses the regional path when the camera sees only a part of it.
// From afar, all the surface still uses the original, cheaper whole-mesh chain. Loading the
// existing pack reproduces the same choice without decoding the source mesh again.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    let near = pageTestCamera()
    var damagedPath:   String
    var damagedOffset: u64

    for run in 2
    {
        var far = near
        far.distance = 100
        var renderer = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
        renderer.settings.screenSpace.enabled = false
        renderer.settings.shadows.enabled     = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)

        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).hasRegions)
        let mesh   = ref (unwrap renderer.meshStreaming).meshes[0]
        let coarse = renderer.meshStreamingStats()
        Swag.require(coarse.resident == 1 and not cameraDrawsPage(ref renderer))
        Swag.require(mesh.regions.count > 1)
        if run == 0
        {
            let index   = (unwrap mesh.pack).packIndex()
            var indices = 0_u64
            for region in mesh.regions
            {
                let finest = region.levels.back()
                indices += finest.indexCount
                Swag.require(finest.part.size <= Streaming.Pack.ChunkSize)
                Swag.require(index.resourceKind(region.resource) == cast(u32, CookedSection.MeshRegions))
            }

            Swag.require(indices == scene.meshes[0].primitives[0].deferred.indexCount)
            Swag.require(index.resourceCount() < mesh.regions.count)
            checkRegionSeams(mesh)
        }

        drawMeshesUntil(ref renderer, ref world, near, target, ref cameraDrawsPage)
        let close = renderer.meshStreamingStats()
        Swag.require(close.failed == 0 and not mesh.regionsFailed)
        Swag.require(close.loader.coalesced > coarse.loader.coalesced)
        Swag.require(close.drawnTriangles > 0 and close.drawnTriangles < mesh.levels[0].indexCount / 3)
        Swag.require(close.loader.bytesRead - coarse.loader.bytesRead < mesh.levels[0].part.size * 2 / 3, "the close view read whole-mesh detail")

        let demand       = ref (unwrap renderer.meshStreaming).pageDemand[0]
        let region       = ref mesh.regions[demand.region]
        let damagedChunk = region.levels[region.wanted].chunk

        var expected: Array!{bool}
        expected.resize(mesh.regions.count)
        for region, index in mesh.regions
        {
            expected[index] = region.resident != NoLevel
        }

        let budget = close.memoryBudget
        renderer.setMeshMemoryBudget(0)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        let constrained = renderer.meshStreamingStats()
        Swag.require(constrained.residentRegions == 0 and constrained.drawnRegions == 0)
        Swag.require(constrained.drawnTriangles > 0)
        renderer.setMeshMemoryBudget(budget)

        // Moving the camera to another part of the mesh releases the former pages and
        // eventually draws the new ones. While they load, a classic level still covers it.
        var moved = near
        moved.target.x = 0.8
        expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
        Swag.require(renderer.meshStreamingStats().drawnTriangles > 0)
        drawMeshesUntil(ref renderer, ref world, moved, target, ref cameraDrawsPage)
        let resident = renderer.meshStreamingStats().residentRegions
        var combined = 0_u32
        for region, index in mesh.regions
        {
            expected[index] = expected[index] or region.resident != NoLevel
            combined        += expected[index] ? 1 : 0
        }

        Swag.require(resident > 0 and resident * 4 < mesh.regions.count and combined > resident)

        // The shared planner keeps the union of both views until a camera leaves the batch.
        let second = expect gpu.createTarget({width: 64, height: 64})
        defer gpu.destroyTarget(second)
        let views: [2] RenderView = [
            {view: renderer.createView(), camera: near,  target: target, settings: renderer.settings},
            {view: renderer.createView(), camera: moved, target: second, settings: renderer.settings}]
        defer
        {
            renderer.destroyView(views[1].view)
            renderer.destroyView(views[0].view)
        }

        for 500
        {
            expect renderer.renderViews(ref world, views)
            let stats = renderer.meshStreamingStats()
            if stats.residentRegions == combined and stats.drawnRegions == resident
            {
                break
            }

            Threading.Thread.sleep(1_ms)
        }

        Swag.require(renderer.meshStreamingStats().residentRegions == combined)
        for region, index in mesh.regions
        {
            Swag.require((region.resident != NoLevel) == expected[index])
        }

        drawMeshesUntil(ref renderer, ref world, moved, target, ref cameraDrawsPage)
        Swag.require(renderer.meshStreamingStats().residentRegions == resident)

        renderer.setMeshLevelError(1)
        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => not cameraDrawsPage(renderer))
        for region in mesh.regions
        {
            Swag.require(region.resident == NoLevel and not region.request.isValid())
        }

        if run == 1
        {
            damagedPath   = mesh.cookPath
            damagedOffset = (unwrap mesh.pack).packIndex().chunk(damagedChunk).fileOffset
        }
    }

    // Close the mapped pack before changing a chunk; Windows denies writes while its reader lives.
    var bytes = expect File.readAllBytes(damagedPath.toString())
    bytes[damagedOffset] ^= 0x80
    discard expect File.writeAllBytes(damagedPath.toString(), bytes.toSlice())
    scope
    {
        var renderer = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
        renderer.settings.screenSpace.enabled = false
        renderer.settings.shadows.enabled     = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).meshes[0].regionsFailed)
        let fallback = renderer.meshStreamingStats()
        Swag.require(fallback.residentRegions == 0 and
                     fallback.drawnRegions == 0 and
                     fallback.drawnTriangles > 0 and
                     fallback.failed == 0)
    }
}
