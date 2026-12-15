#global private

using Core, Core.Math, Assets

func pageTestCamera()->OrbitCamera => {target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

func cameraDrawsPage(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0

// Counts edges by position so that a boundary shared by two clusters is an interior edge.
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

// Cooks the cluster hierarchy of `primitive` in memory.
func cookClusters(primitive: *const Primitive)->CookedClusterDag
{
    let streams = GeometryStreams.build(primitive)
    return MeshPageCook.build(primitive, geometryHead(primitive, streams), streams.view(primitive.indices.toSlice()))
}

// Returns the bytes of a pack holding `dag`.
func packClusters(dag: CookedClusterDag)->Array!{u8}
{
    var writer = Streaming.Pack.Writer.create(MeshCook.cooker().producer(), 1)
    MeshPageCook.writeDag(ref writer, dag)
    return writer.finish()
}

func sameBytes(a, b: [..] const u8)->bool => a.count == b.count and (a.count == 0 or Memory.compare(a.buffer, b.buffer, a.count) == 0)

// Returns the clusters a cut draws for an eye at `eye`, everything in view; with `resident`, only
// the groups marked resident refine.
func cutOf(dag: *const MeshClusterDag, eye: Vector3, error: f32, resident: bool = false)->Array!{u32}
{
    let view = MeshClusterView{frustum: Frustum3.fromMatrix(Matrix4x4.createOrthographic(-10, 10, -10, 10, -10, 10)),
                               transform: Matrix4x4.createIdentity(),
                               eye: eye,
                               pixels: 1000,
                               scale: 1,
                               error: error,
                               resident: resident}
    var refine: Array!{f32}
    dag.cut(ref refine, view)
    var result: #returntype
    discard dag.drawn(refine.toSlice(), view.frustum, ref result)
    return result
}

// Returns the indices of the clusters `cut` draws.
func indicesOf(dag: *const MeshClusterDag, cut: [..] const u32)->u64
{
    var result = 0_u64
    for cluster in cut
    {
        result += dag.clusters[cluster].indexCount
    }

    return result
}

// Requires the clusters of `cut` to form the surface the original triangles form: every edge
// shared by at most two triangles, and the open edges exactly those of `border`.
func checkWatertight(cooked: *const CookedClusterDag, cut: [..] const u32, vertices: *HashTable!{[3] u32, u32}, border: *const HashTable!{u64, u32})
{
    var edges: HashTable!{u64, u32}
    for cluster in cut
    {
        let geometry = expect geometryOf(cooked.parts[cluster].toSlice())
        countRegionEdges(geometry.view, vertices, ref edges)
    }

    for edge, count in edges
    {
        Swag.require(count <= 2, "a cut draws a surface twice")
        Swag.require(count == 2 or border.tryFind(edge) != null, "a cut opened a crack")
    }

    for edge, _ in deref border
    {
        let found = edges.tryFind(edge)
        Swag.require(found and found.value == 1, "a cut moved the border of the surface")
    }
}

// Fill one cluster with distinct vertices. Spatial ordering reverses the
// input triangles, and the second stream must follow each remapped vertex.
#test
{
    var shape: Primitive
    for triangle in MeshPageCook.ClusterTriangles
    {
        let x = cast(f32, (MeshPageCook.ClusterTriangles - triangle) * 2)
        shape.positions.add(Vector3{x, 0, 0})
        shape.positions.add(Vector3{x + 1, 0, 0})
        shape.positions.add(Vector3{x, 1, 0})
        for corner in 3
        {
            let index = triangle * 3 + corner
            shape.indices.add(cast(u32, index))
            shape.colors.add(Vector4{cast(f32, index) / 1024, 0, 0, 1})
        }
    }

    let cooked = cookClusters(ref shape)
    Swag.require(cooked.parts.count == 1)
    let geometry = expect geometryOf(cooked.parts[0].toSlice())
    let view = geometry.view
    Swag.require(view.indices.count == shape.indices.count and view.vertices.count == shape.positions.count)
    Swag.require(view.hasColors and view.extras.count == shape.colors.count * 4)
    for local, index in view.indices
    {
        let original = (MeshPageCook.ClusterTriangles - 1 - index / 3) * 3 + index % 3
        Swag.require(local == index)
        Swag.require(view.vertices[local].position == shape.positions[original])
        Swag.require(view.extras[local * 4] == shape.colors[original].x)
    }
}

// The original sphere vertices have five higher-index neighbours, exercising
// overflow. Unreferenced copies force the sparse path without moving any edge.
#test
{
    let sphere = icosphere(3)
    var shape: Primitive
    shape.positions.add(sphere.positions.toSlice())
    shape.normals.add(sphere.positions.toSlice())
    shape.indices.add(sphere.indices.toSlice())
    checkEdgeOwners(ref shape)
}

// Each corner can be the collapsed edge after matching positions. Compare
// direct edge ownership with the sparse table on the same degenerate faces.
#test
{
    let sphere = icosphere(3)
    var shape: Primitive
    shape.positions.add(sphere.positions.toSlice())
    shape.normals.add(sphere.positions.toSlice())
    shape.indices.add(sphere.indices.toSlice())
    for corner in 3
    {
        let triangle = corner * MeshPageCook.ClusterTriangles * 3
        let original = shape.indices[triangle + corner]
        let copy = cast(u32, shape.positions.count)
        shape.positions.add(sphere.positions[original])
        shape.normals.add(sphere.positions[original])
        shape.indices[triangle + (corner + 1) % 3] = copy
    }
    checkEdgeOwners(ref shape)
}

func checkEdgeOwners(shape: *Primitive)
{
    let dense = cookClusters(shape)
    Swag.require(dense.clusters.count > 1)
    let sphere = icosphere(3)
    for 3
    {
        shape.positions.add(sphere.positions.toSlice())
        shape.normals.add(sphere.positions.toSlice())
    }

    let sparse = cookClusters(shape)
    Swag.require(sameBytes(MeshPageCook.descriptorOf(dense).toSlice(), MeshPageCook.descriptorOf(sparse).toSlice()))
    Swag.require(dense.parts.count == sparse.parts.count)
    for part, index in dense.parts
    {
        Swag.require(sameBytes(part.toSlice(), sparse.parts[index].toSlice()))
    }
}

// The hierarchy of a dense primitive keeps its invariants, reduces it far below what independent
// regions allow, gives watertight cuts at every threshold and with missing pages, cooks the same
// bytes twice, and is refused once it is inconsistent.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]

    let cooked = cookClusters(shape)
    let again  = cookClusters(shape)
    Swag.require(sameBytes(MeshPageCook.descriptorOf(cooked).toSlice(), MeshPageCook.descriptorOf(again).toSlice()))
    Swag.require(cooked.parts.count == again.parts.count)
    for part, index in cooked.parts
    {
        Swag.require(sameBytes(part.toSlice(), again.parts[index].toSlice()))
    }

    let bytes = packClusters(cooked)
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let dag   = readMeshClusters(ref index, cast(u32, shape.indices.count))
    Swag.require(dag.clusters.count == cooked.clusters.count and dag.groups.count > 2)
    Swag.require(readMeshClusters(ref index, cast(u32, shape.indices.count) + 3).isEmpty())

    // Parents are never more precise than their children and enclose them.
    var depths: Array!{u32}
    depths.resize(dag.groups.count)
    for cluster in dag.clusters
    {
        Swag.require(cluster.indexCount <= MeshPageCook.ClusterTriangles * 3)
        if cluster.source == MeshPageCook.NoGroup
        {
            continue
        }

        let parent = dag.groups[cluster.group]
        let source = dag.groups[cluster.source]
        Swag.require(source.error <= parent.error)
        Swag.require((source.center - parent.center).length() + source.radius <= parent.radius)
        depths[cluster.group] = Math.max(depths[cluster.group], depths[cluster.source] + 1)
    }

    // The root is far coarser than independent regions can get, each with its shared positions locked.
    let root = dag.groups[dag.root()]
    var rootTriangles = 0_u64
    for cluster in dag.clusters.toSlice()[root.firstChild until root.firstChild + root.childCount]
    {
        rootTriangles += cluster.indexCount / 3
    }

    var owners: HashTable!{[3] u32, u32}
    var level0: Array!{u32}
    for cluster, number in dag.clusters where cluster.source == MeshPageCook.NoGroup
    {
        level0.add(cast(u32, number))
        let geometry = expect geometryOf(cooked.parts[number].toSlice())
        for vertex in geometry.view.vertices
        {
            let p            = vertex.position
            let key: [3] u32 = [cast #bit (u32, p.x), cast #bit (u32, p.y), cast #bit (u32, p.z)]
            let found        = owners.findOrAdd(key)
            if not found.value
            {
                found.value = cast(u32, number + 1)
            }
            else if found.value != number + 1
            {
                found.value = Swag.U32.Max
            }
        }
    }

    var floor = 0_u64
    for number in level0
    {
        let geometry = expect geometryOf(cooked.parts[number].toSlice())
        var streams  = GeometryStreams{extraSets: geometry.view.extraSets, hasColors: geometry.view.hasColors, flatNormals: geometry.view.flatNormals}
        var locked: Array!{bool}
        streams.vertices.add(geometry.view.vertices)
        streams.extras.add(geometry.view.extras)
        for vertex in geometry.view.vertices
        {
            let p = vertex.position
            let key: [3] u32 = [cast #bit (u32, p.x), cast #bit (u32, p.y), cast #bit (u32, p.z)]
            locked.add(owners.find(key).value == Swag.U32.Max)
        }

        let levels = MeshCook.cookLevels(geometry.head, streams, geometry.view.indices, dag.clusters[number].bounds.radius(), locked.toSlice())
        floor += levels.infos.back().indexCount / 3
    }

    Console.printf("cluster hierarchy: % triangles, % clusters (% original), % groups, depth %, root % triangles, independent region floor % triangles\n",
                   shape.indices.count / 3,
                   dag.clusters.count,
                   level0.count,
                   dag.groups.count,
                   depths[dag.root()],
                   rootTriangles,
                   floor)
    Swag.require(rootTriangles * 4 < floor)

    // Cuts at several thresholds, near one corner and from afar, stay watertight.
    var vertices: HashTable!{[3] u32, u32}
    var border:   HashTable!{u64, u32}
    let finest = cutOf(ref dag, {-1, 0.2, -1}, 0)
    Swag.require(indicesOf(ref dag, finest.toSlice()) == shape.indices.count)
    scope
    {
        var edges: HashTable!{u64, u32}
        for cluster in finest
        {
            let geometry = expect geometryOf(cooked.parts[cluster].toSlice())
            countRegionEdges(geometry.view, ref vertices, ref edges)
        }

        for edge, count in edges where count == 1
        {
            border.add(edge, 1)
        }
    }

    var mixed = false
    let near  = Vector3{-1, 0.2, -1}
    for error in [0.25_f32, 1, 4, 16]
    {
        let cut = cutOf(ref dag, near, error)
        checkWatertight(ref cooked, cut.toSlice(), ref vertices, ref border)
        var original, simplified = false
        for cluster in cut
        {
            original   = original or dag.clusters[cluster].source == MeshPageCook.NoGroup
            simplified = simplified or dag.clusters[cluster].source != MeshPageCook.NoGroup
        }

        mixed = mixed or (original and simplified)
    }

    Swag.require(mixed, "no cut mixed levels")
    let far = cutOf(ref dag, {0, 40, 0}, 1)
    checkWatertight(ref cooked, far.toSlice(), ref vertices, ref border)
    Swag.require(indicesOf(ref dag, far.toSlice()) * 8 < shape.indices.count)

    // Missing pages leave their ancestors in place: the cut is coarser, and still watertight.
    var partial = readMeshClusters(ref index, cast(u32, shape.indices.count))
    let wanted  = cutOf(ref partial, near, 0.25)
    Swag.require(cutOf(ref partial, near, 0.25, resident: true).isEmpty(), "a cut drew without its root page")
    for ref group, number in partial.groups
    {
        group.resident = number == partial.root() or number % 3 != 1
    }

    let fallback = cutOf(ref partial, near, 0.25, resident: true)
    checkWatertight(ref cooked, fallback.toSlice(), ref vertices, ref border)
    Swag.require(indicesOf(ref partial, fallback.toSlice()) < indicesOf(ref partial, wanted.toSlice()))
    for cluster in fallback
    {
        let group = partial.clusters[cluster].group
        Swag.require(partial.groups[group].resident)
    }

    // A producer less precise than the group it feeds breaks the cut: the pack is refused.
    var damaged = cookClusters(shape)
    for cluster in damaged.clusters where cluster.source != MeshPageCook.NoGroup
    {
        damaged.groups[cluster.source].error = Swag.F32.Max
        break
    }

    let damagedBytes = packClusters(damaged)
    let damagedIndex = expect Streaming.Pack.Index.parse(damagedBytes.toSlice())
    Swag.require(readMeshClusters(ref damagedIndex, cast(u32, shape.indices.count)).isEmpty())
}

// A dense static primitive chooses the cluster path when the camera sees only a part of it.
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

        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).hasClusters)
        let mesh   = ref (unwrap renderer.meshStreaming).meshes[0]
        let dag    = ref mesh.clusters
        let coarse = renderer.meshStreamingStats()
        Swag.require(coarse.resident == 1 and not cameraDrawsPage(ref renderer))
        Swag.require(dag.groups.count > 2 and coarse.regions == dag.clusters.count)
        if run == 0
        {
            let index   = (unwrap mesh.pack).packIndex()
            var indices = 0_u64
            for cluster in dag.clusters where cluster.source == MeshPageCook.NoGroup
            {
                indices += cluster.indexCount
            }

            for group in dag.groups
            {
                Swag.require(index.resourceKind(group.resource) == cast(u32, CookedSection.MeshClusters))
            }

            Swag.require(indices == scene.meshes[0].primitives[0].deferred.indexCount)
            Swag.require(index.resourceCount() < dag.clusters.count)
        }

        drawMeshesUntil(ref renderer, ref world, near, target, ref cameraDrawsPage)
        let close = renderer.meshStreamingStats()
        Swag.require(close.failed == 0 and not mesh.clustersFailed)
        Swag.require(close.drawnTriangles > 0 and close.drawnTriangles < mesh.levels[0].indexCount / 3)

        // Coarse groups span the whole surface, so the close view reads them, but only the
        // finer pages near the camera: less than the classic finest level.
        var pages = 0_u64
        for group in dag.groups
        {
            pages += group.bytes
        }

        if run == 0
        {
            Console.printf("close cluster view: % triangles drawn in % clusters, % page bytes read of %, classic finest level % bytes\n",
                           close.drawnTriangles,
                           close.drawnRegions,
                           close.loader.bytesRead - coarse.loader.bytesRead,
                           pages,
                           mesh.levels[0].bytes)
        }

        Swag.require(close.loader.bytesRead - coarse.loader.bytesRead < mesh.levels[0].bytes, "the close view read more than the finest level")
        Swag.require(close.residentRegions * 2 < dag.clusters.count)

        // The clusters of one page share its buffers: the shading pass binds each page drawn once,
        // and siblings that follow each other draw as one range.
        var drawnPages: HashTable!{u32, u32}
        for cluster in dag.clusters where cluster.slot != NoLevel
        {
            for level in renderer.meshPageDrawLevels where level == cluster.slot
            {
                discard drawnPages.findOrAdd(cluster.group)
            }
        }

        var draws, binds = 0_u64
        for command in device.lastPassInto(.Rgba16Float).commands
        {
            switch command.kind
            {
            case .DrawIndexed:    draws += 1
            case .SetIndexBuffer: binds += 1
            default: break
            }
        }

        if run == 0
        {
            Console.printf("close cluster view: % pages drawn, % draw calls, % index buffers bound\n", drawnPages.count, draws, binds)
        }

        Swag.require(draws <= close.drawnRegions and binds == drawnPages.count)

        // The root page is planned first; damaging it later makes the hierarchy fail.
        let demand       = (unwrap renderer.meshStreaming).pageDemand[0]
        let index        = (unwrap mesh.pack).packIndex()
        let damagedChunk = index.resourceChunks(dag.groups[demand.group].resource).first
        Swag.require(demand.group == dag.root())

        var expected: Array!{bool}
        expected.resize(dag.groups.count)
        for group, number in dag.groups
        {
            expected[number] = group.resident
        }

        let budget = close.memoryBudget
        renderer.setMeshMemoryBudget(0)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        let constrained = renderer.meshStreamingStats()
        Swag.require(constrained.residentRegions == 0 and constrained.drawnRegions == 0)
        Swag.require(constrained.drawnTriangles > 0)
        renderer.setMeshMemoryBudget(budget)
        drawMeshesUntil(ref renderer, ref world, near, target, ref cameraDrawsPage)

        // Moving the camera to another part of the mesh draws the ancestors that stay resident
        // while the new pages load, then releases the former pages.
        var moved = near
        moved.target.x = 0.8
        expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
        Swag.require(cameraDrawsPage(ref renderer), "resident ancestors did not stand in for missing pages")
        drawMeshesUntil(ref renderer, ref world, moved, target, ref cameraDrawsPage)
        let resident = renderer.meshStreamingStats().residentRegions
        var combined = 0_u32
        for group, number in dag.groups
        {
            expected[number] = expected[number] or group.resident
            if expected[number]
            {
                combined += group.childCount
            }
        }

        Swag.require(resident > 0 and resident * 2 < dag.clusters.count and combined > resident)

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
            if stats.residentRegions == combined
            {
                break
            }

            Threading.Thread.sleep(1_ms)
        }

        Swag.require(renderer.meshStreamingStats().residentRegions == combined)
        for group, number in dag.groups
        {
            Swag.require(group.resident == expected[number])
        }

        drawMeshesUntil(ref renderer, ref world, moved, target, ref cameraDrawsPage)
        Swag.require(renderer.meshStreamingStats().residentRegions == resident)

        renderer.setMeshLevelError(1)
        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => not cameraDrawsPage(renderer))
        for group in dag.groups
        {
            Swag.require(not group.resident and not group.request.isValid())
        }

        if run == 1
        {
            damagedPath   = mesh.cookPath
            damagedOffset = index.chunk(damagedChunk).fileOffset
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
        drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).meshes[0].clustersFailed)
        let fallback = renderer.meshStreamingStats()
        Swag.require(fallback.residentRegions == 0 and
                     fallback.drawnRegions == 0 and
                     fallback.drawnTriangles > 0 and
                     fallback.failed == 0)
    }
}

// Returns the triangles the casters of every shadow view of the last frame drew from clusters of
// `dag`, and adds the number of the other casters to `classic`.
func shadowClusterTriangles(renderer: *const Renderer, dag: *const MeshClusterDag, classic: *u64)->u64
{
    var slots: HashTable!{u32, u32}
    for cluster in dag.clusters where cluster.slot != NoLevel
    {
        slots.add(cluster.slot, 1)
    }

    var result = 0_u64
    for view in renderer.shadows.views.toSlice()[0 until renderer.shadows.viewCount]
    {
        for key in view.keys
        {
            let level = renderer.drawPipelines[key & Renderer.DrawIndexMask].level
            if level != NoLevel and slots.tryFind(level)
            {
                result += renderer.meshLevels[level].indexCount / 3
            }
            else
            {
                deref classic += 1
            }
        }
    }

    return result
}

// The casters of a dense primitive cut its hierarchy in texels of each shadow view, and stream the
// pages that cut refines; from afar, they draw the cheaper classic level.
#test
{
    var files     = documentFiles()
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = writeWavesDocument(ref files, 144, 0.025)
    var scene = expect Scene.load(path.toString(), {deferMeshBuffers: true})
    scene.lights.add(Light{kind: .Directional, intensity: 3})
    scene.nodes.add(Node{light: 0, rotation: Quaternion.fromAxisAngle({1, 0, 0}, -Math.ConstF32.Pi / 3)})
    scene.roots.add(cast(u32, scene.nodes.count - 1))
    var world: RenderWorld
    world.extract(ref scene)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var renderer = expect Renderer.create(gpu, {cook: {directory: directory, racyWindow: 0}})
    renderer.settings.screenSpace.enabled = false
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)

    let near = pageTestCamera()
    var far  = near
    far.distance = 100
    drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).hasClusters)
    let dag     = ref (unwrap renderer.meshStreaming).meshes[0].clusters
    var classic = 0_u64
    Swag.require(shadowClusterTriangles(ref renderer, dag, ref classic) == 0 and classic > 0, "a far caster cut its hierarchy")

    // Close to the surface, the cascades cut the hierarchy, and their pages stay resident.
    drawMeshesUntil(ref renderer, ref world, near, target, ref cameraDrawsPage)
    expect renderer.render(ref world, near, target, {0, 0, 0, 1})
    classic = 0
    let clustered = shadowClusterTriangles(ref renderer, dag, ref classic)
    let finest    = (unwrap renderer.meshStreaming).meshes[0].levels[0].indexCount / 3
    Console.printf("close shadow casters: % triangles in % views, % from clusters\n", renderer.shadowTriangles, renderer.shadows.viewCount, clustered)
    Swag.require(clustered > 0, "no caster cut the hierarchy")
    Swag.require(renderer.shadowTriangles < finest * renderer.shadows.viewCount)

    // The shadow views alone keep their pages: without them the plan releases the pages they refined.
    var refined: Array!{bool}
    for group in dag.groups
    {
        refined.add(group.resident)
    }

    renderer.setMeshShadowLevelError(1e6)
    drawMeshesUntil(ref renderer, ref world, near, target, ref cameraDrawsPage)
    var released = false
    for group, number in dag.groups
    {
        Swag.require(not group.resident or refined[number], "a page loaded without a view refining it")
        released = released or (refined[number] and not group.resident)
    }

    Swag.require(released, "the shadow views did not hold pages of their own")
}
