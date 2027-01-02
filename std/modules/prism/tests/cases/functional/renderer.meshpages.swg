#global private

using Core, Core.Math, Core.Math.Geometry

func pageTestCamera()->OrbitCamera => {target: {0, 0, 0}, distance: 0.12, sceneRadius: 2, pitch: Angle.fromDegrees(75)}

func cameraDrawsPage(renderer: *Renderer)->bool => renderer.meshStreamingStats().drawnRegions > 0

// Reports whether the camera draws clusters and every cluster the plan keeps for the views of the
// last frame, the shadow views included, is resident.
func clusterDemandMet(renderer: *Renderer)->bool
{
    let streaming = unwrap renderer.meshStreaming
    let plan = ref renderer.meshClusterPlan
    for key in plan.order.toSlice()[0 until plan.kept]
    {
        let load = plan.entries[key & 0xFFFF_FFFF].load
        if not streaming.meshes[load.mesh].clusters.clusters[load.cluster].resident
        {
            return false
        }
    }

    return cameraDrawsPage(renderer)
}

// Draws `camera` until the clusters settle: the demand is met and a further settled run of
// frames loads and releases none. A progressive refinement can open a frontier one frame after
// the demand of the previous frame is met.
func settleClusters(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)
{
    for _ in 100
    {
        drawMeshesUntil(renderer, world, camera, target, ref clusterDemandMet)
        let before = renderer.meshStreamingStats()
        drawMeshesUntil(renderer, world, camera, target, ref clusterDemandMet)
        let after = renderer.meshStreamingStats()
        if after.loadedRegions == before.loadedRegions and after.releasedRegions == before.releasedRegions
        {
            return
        }
    }

    Swag.require(false, "the clusters did not settle")
}

// Release bytes of clusters the close view of the waves reads at most, cold: the 160,736
// bytes of the whole pages of the groups its cut refines, 829,304 before the pages were quantized
// (std.prism.099). A refined group needs every child, in view or not, so that a moving view never
// reaches one missing; reading only the children in view took 104,408 bytes of float pages, and
// sent whole regions of a moving view back to coarser products.
const ReleaseCloseViewBytes = 160_736_u64

// Counts edges by position so that a boundary shared by two clusters is an interior edge.
func countRegionEdges(geometry: GeometryView, vertices: *HashTable!{#type [3] u32, u32}, edges: *HashTable!{u64, u32})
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

// Raw cooked pages contain the exact words the pool would build from compact pages.
#test
{
    let shape = clusterPageShape(24)
    let compact = cookClusters(ref shape)
    let streams = GeometryStreams.build(ref shape)
    let raw = MeshPageCook.build(ref shape, geometryHead(ref shape, streams), streams.view(shape.indices.toSlice()), uploadReady: true)
    Swag.require(raw.parts.count == compact.parts.count and not raw.parts.isEmpty())
    let packed = packClusters(raw)
    let index  = expect Streaming.Pack.Index.parse(packed.toSlice())
    let dag    = readMeshClusters(ref index, cast(u32, shape.indices.count))
    Swag.require(dag.clusters.count == raw.parts.count)
    var expanded = 0_u64
    for ref page, number in raw.parts
    {
        let compactBytes = compact.parts[number].toSlice()
        let widened = ClusterPage.widened(compactBytes)
        let expected = widened.isEmpty() ? compactBytes : widened.toSlice()
        expanded += widened.isEmpty() ? 0 : 1
        let cluster = ref dag.clusters[number]
        let range = index.resourceChunks(cluster.resource)
        Swag.require(range.count == 1 and cluster.uploadReady and cluster.poolBytes() == expected.count)
        let chunk = index.chunk(range.first)
        Swag.require(chunk.codec == .None and chunk.outputSize == expected.count)
        let bytes = packed.toSlice()[chunk.fileOffset until chunk.fileOffset + chunk.storedSize]
        let header = expect ClusterPage.check(bytes)
        Swag.require(header.layout & ClusterPage.WideIndices)
        Swag.require(sameBytes(bytes, expected) and sameBytes(bytes, page.toSlice()))
    }

    Swag.require(expanded > 0)
}

// Returns the clusters a cut draws for an eye at `eye`, everything in view; with `resident`, as far
// as the clusters marked resident allow.
func cutOf(dag: *const MeshClusterDag, eye: Vector3, error: f32, resident: bool = false)->Array!{u32}
{
    // Keep every cluster inside the test frustum. The LOD projection
    // itself is perspective and looks from each eye toward the mesh.
    let forward = (Vector3{} - eye).normalized()
    let view    = MeshClusterView{frustum: Frustum3.fromMatrix(Matrix4x4.createOrthographic(-10, 10, -10, 10, -10, 10)),
                                  transform: Matrix4x4.createIdentity(),
                                  eye: eye,
                                  depth: {forward.x, forward.y, forward.z, 0},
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
func checkWatertight(cooked: *const CookedClusterDag, cut: [..] const u32, vertices: *HashTable!{#type [3] u32, u32}, border: *const HashTable!{u64, u32})
{
    var edges: HashTable!{u64, u32}
    for cluster in cut
    {
        let geometry = expect ClusterPage.decode(cooked.parts[cluster].toSlice())
        countRegionEdges(geometry.view(), vertices, ref edges)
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
        for corner in 3_u32
        {
            let index = triangle * 3 + corner
            shape.indices.add(cast(u32, index))
            shape.colors.add(Vector4{cast(f32, index) / 1024, 0, 0, 1})
        }
    }

    let cooked = cookClusters(ref shape)
    Swag.require(cooked.parts.count == 1)
    let geometry = expect ClusterPage.decode(cooked.parts[0].toSlice())
    let view     = geometry.view()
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
        let copy     = cast(u32, shape.positions.count)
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

    // Keep the geometry fixed and cross the direct row limit by one vertex.
    let triangles = shape.indices.count / 3
    let leaves    = (triangles + MeshPageCook.ClusterTriangles - 1) / MeshPageCook.ClusterTriangles
    let limit     = leaves * MeshPageCook.ClusterTriangles * 2
    Swag.require(shape.positions.count < limit)
    for extra in 2_u32
    {
        while shape.positions.count < limit + extra
        {
            shape.positions.add({1, 0, 0})
            shape.normals.add({1, 0, 0})
        }

        let padded = cookClusters(shape)
        Swag.require(sameBytes(MeshPageCook.descriptorOf(dense).toSlice(), MeshPageCook.descriptorOf(padded).toSlice()))
        Swag.require(dense.parts.count == padded.parts.count)
        for part, index in dense.parts
        {
            Swag.require(sameBytes(part.toSlice(), padded.parts[index].toSlice()))
        }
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

    var owners: HashTable!{#type [3] u32, u32}
    var level0: Array!{u32}
    for cluster, number in dag.clusters where cluster.source == MeshPageCook.NoGroup
    {
        level0.add(cast(u32, number))
        let geometry = expect ClusterPage.decode(cooked.parts[number].toSlice())
        for vertex in geometry.view().vertices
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
        let geometry = expect ClusterPage.decode(cooked.parts[number].toSlice())
        let view     = geometry.view()
        var streams  = GeometryStreams{extraSets: view.extraSets, hasColors: view.hasColors, flatNormals: view.flatNormals}
        var locked: Array!{bool}
        streams.vertices.add(view.vertices)
        streams.extras.add(view.extras)
        for vertex in view.vertices
        {
            let p = vertex.position
            let key: [3] u32 = [cast #bit (u32, p.x), cast #bit (u32, p.y), cast #bit (u32, p.z)]
            locked.add(owners.find(key).value == Swag.U32.Max)
        }

        let levels = MeshCook.cookLevels(geometry.head, streams, view.indices, dag.clusters[number].bounds.radius(), locked.toSlice())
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
    var vertices: HashTable!{#type [3] u32, u32}
    var border:   HashTable!{u64, u32}
    let finest = cutOf(ref dag, {-1, 0.2, -1}, 0)
    Swag.require(indicesOf(ref dag, finest.toSlice()) == shape.indices.count)
    scope
    {
        var edges: HashTable!{u64, u32}
        for cluster in finest
        {
            let geometry = expect ClusterPage.decode(cooked.parts[cluster].toSlice())
            countRegionEdges(geometry.view(), ref vertices, ref edges)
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

    // Missing clusters leave their ancestors in place: the cut is coarser, and still watertight,
    // whichever clusters are missing.
    var partial = readMeshClusters(ref index, cast(u32, shape.indices.count))
    let wanted  = cutOf(ref partial, near, 0.25)
    Swag.require(cutOf(ref partial, near, 0.25, resident: true).isEmpty(), "a cut drew without the children of its root")
    let shares   = [0.35_f32, 0.7, 0.9, 0.98]
    let eyes     = [near, Vector3{0.6, 0.1, 0.4}, Vector3{0, 3, 0}]
    let errors   = [0_f32, 0.25, 1]
    var noise    = TestNoise{}
    var coarser  = 0_u64
    var refining = 0_u64
    for trial in 96
    {
        for ref cluster in partial.clusters
        {
            cluster.resident = cluster.group == partial.root() or noise.next() < shares[trial % 4]
        }

        let eye      = eyes[trial % 3]
        let error    = errors[(trial / 3) % 3]
        let fallback = cutOf(ref partial, eye, error, resident: true)
        checkWatertight(ref cooked, fallback.toSlice(), ref vertices, ref border)
        for cluster in fallback
        {
            Swag.require(partial.clusters[cluster].resident, "a cut drew a cluster that is not resident")
        }

        if indicesOf(ref partial, fallback.toSlice()) < indicesOf(ref partial, cutOf(ref partial, eye, error).toSlice())
        {
            coarser += 1
        }

        // The cut refines past the root whenever the clusters allow it.
        if fallback.count > partial.groups[partial.root()].childCount
        {
            refining += 1
        }
    }

    // How many trials refine depends on the rounding of the cooked errors, so ask for a clear share.
    Swag.require(coarser > 24 and refining > 12, "missing clusters did not change the cut")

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

// Reports whether box `outer` contains box `inner`.
func boxEncloses(outer, inner: Bounds)->bool
{
    return outer.min.x <= inner.min.x and
           outer.min.y <= inner.min.y and
           outer.min.z <= inner.min.z and
           outer.max.x >= inner.max.x and
           outer.max.y >= inner.max.y and
           outer.max.z >= inner.max.z
}

// The bounding hierarchy a traversal of the cut walks (std.prism.098): each group reaches exactly
// as far as its children and the groups that produced them, so its box contains every box below
// it, and the error of a group is never below that of a group below it. A reach that leaves out a
// child, or one of the groups below, is refused.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]

    let cooked = cookClusters(shape)
    let bytes  = packClusters(cooked)
    let index  = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let dag    = readMeshClusters(ref index, cast(u32, shape.indices.count))
    Swag.require(dag.groups.count > 2)

    var below = 0_u64
    for group, number in dag.groups
    {
        Swag.require(boxEncloses(group.reach, group.bounds), "a group does not reach its children")
        var expected: Bounds
        for cluster in dag.childrenOf(cast(u32, number))
        {
            expected.add(cluster.bounds)
            if cluster.source != MeshPageCook.NoGroup
            {
                let source = dag.groups[cluster.source]
                Swag.require(boxEncloses(group.reach, source.reach), "a group does not reach a group below it")
                Swag.require(source.error <= group.error, "a group below is coarser than the group above it")
                expected.add(source.reach)
                below += 1
            }
        }

        Swag.require(group.reach.min == expected.min and group.reach.max == expected.max, "a group reaches farther than what lies below it")
    }

    Swag.require(below > 0)

    // A group that does not reach the groups below it would let a traversal skip what a view
    // refines: the pack is refused.
    var damaged = cookClusters(shape)
    let last    = damaged.groups.count - 2
    damaged.groups[last].reach = damaged.clusters[damaged.groups[last].firstChild].bounds
    let damagedBytes = packClusters(damaged)
    let damagedIndex = expect Streaming.Pack.Index.parse(damagedBytes.toSlice())
    Swag.require(readMeshClusters(ref damagedIndex, cast(u32, shape.indices.count)).isEmpty())
}

// Returns the view of the hierarchy of the waves, placed at the origin, by `camera` on a square
// target of `size` pixels, with an error of `error` pixels.
func clusterViewOf(camera: OrbitCamera, size: f32, error: f32)->MeshClusterView
{
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1))
    return {frustum: Frustum3.fromMatrix(viewProjection),
            transform: Matrix4x4.createIdentity(),
            eye: camera.position(),
            depth: clusterLodDepth(viewProjection),
            pixels: size * 0.5 / Math.tan(camera.verticalFov.radians * 0.5),
            scale: 1,
            error: error}
}

// What streaming the clusters a sequence of views needs, as the renderer plans them, reads.
struct ClusterStreamRun
{
    bytesRead: u64     // Bytes of every cluster read.
    loads:     u64     // Clusters read.
    releases:  u64     // Clusters released.
    steps:     u64     // Plans until the resident cut of the last view was its wanted cut.
}

// Streams the clusters of `dag` that `view` needs, from the residency the clusters hold, as the
// renderer plans them: each plan reads at most `budget` bytes, the most needed clusters first, and
// releases those the view no longer needs. Requires every resident cut on the way to draw only
// resident clusters, then the last one to be the wanted cut, with nothing else resident.
func streamClusters(dag: *MeshClusterDag, view: MeshClusterView, budget: u64, run: *ClusterStreamRun)
{
    var wanted, resident:    Array!{f32}
    var demand, drawn, keys: Array!{u32}
    dag.cut(ref wanted, view)
    for step in 256
    {
        resident.clear()
        resident.add(wanted.toSlice())
        dag.keepResident(ref resident, view.frustum)
        drawn.clear()
        discard dag.drawn(resident.toSlice(), view.frustum, ref drawn)
        for cluster in drawn
        {
            Swag.require(dag.clusters[cluster].resident, "a resident cut drew a cluster that is not resident")
        }

        demand.clear()
        dag.demand(wanted.toSlice(), resident.toSlice(), ref demand)
        var needed: Array!{bool}
        needed.resize(dag.clusters.count)
        for cluster in demand
        {
            needed[cluster] = true
        }

        var missing = 0_u64
        for ref cluster, number in dag.clusters
        {
            if cluster.resident and not needed[number]
            {
                cluster.resident = false
                run.releases     += 1
            }

            if needed[number] and not cluster.resident
            {
                missing += 1
            }
        }

        if missing == 0
        {
            for value, group in resident
            {
                Swag.require(value == wanted[group], "the clusters a view needs did not complete its cut")
            }

            run.steps += step
            return
        }

        // The most needed first, as the group of each is refined; ancestors on a tie.
        keys.clear()
        keys.add(demand.toSlice())
        let values = ref wanted
        keys.sort(func|values, dag|(x, y: u32)->s32
        {
            let first  = dag.clusters[x].group
            let second = dag.clusters[y].group
            let a      = (deref values)[first]
            let b      = (deref values)[second]
            return a != b ? (a > b ? -1 : 1) : second <=> first
        })

        var room = budget
        for number in keys
        {
            let cluster = ref dag.clusters[number]
            if cluster.resident
            {
                continue
            }

            if cluster.bytes > room
            {
                break
            }

            room             -= cluster.bytes
            cluster.resident = true
            run.bytesRead    += cluster.bytes
            run.loads        += 1
        }
    }

    Swag.require(false, "the clusters a view needs did not settle")
}

// A view reads the clusters it draws, those standing in for them while they load, and the
// children of each group its cut refines: from nothing resident, the close view of the waves
// reads the pages its groups hold, and keeps what it draws and the other children of the groups
// it refines, in view or not. A budget of reads per plan refines the cut level by level, every
// step drawing only resident clusters, and moving the camera reads only what comes into view.
#test
{
    var files = documentFiles()
    let path  = writeWavesDocument(ref files, 144, 0.025)
    let scene = expect Scene.load(path.toString())
    let shape = ref scene.meshes[0].primitives[0]
    let bytes = packClusters(cookClusters(shape))
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())
    var dag   = readMeshClusters(ref index, cast(u32, shape.indices.count))
    Swag.require(not dag.isEmpty())

    // Each cluster reads on its own: its resource has chunks no other cluster shares.
    var owned: Array!{bool}
    owned.resize(index.chunkCount())
    for cluster in dag.clusters
    {
        let chunks = index.resourceChunks(cluster.resource)
        Swag.require(chunks.count >= 1)
        for chunk in chunks.first until chunks.first + chunks.count
        {
            Swag.require(not owned[chunk], "two clusters share a chunk")
            owned[chunk] = true
        }
    }

    var total = 0_u64
    for cluster in dag.clusters
    {
        total += cluster.bytes
    }

    // The close view at once: the groups its wanted cut refines held this many bytes as pages.
    let view = clusterViewOf(pageTestCamera(), 64, 1)
    var wanted: Array!{f32}
    dag.cut(ref wanted, view)
    var pages = 0_u64
    for group, number in dag.groups where wanted[number] > 0
    {
        pages += group.bytes
    }

    // It keeps what it draws, the children of the root, and every other child of a group it
    // refines that no refined group replaces.
    var drawn: Array!{u32}
    discard dag.drawn(wanted.toSlice(), view.frustum, ref drawn)
    var drawnBytes, keptBytes = 0_u64
    for cluster in drawn
    {
        drawnBytes += dag.clusters[cluster].bytes
    }

    for cluster in dag.clusters where wanted[cluster.group] > 0
    {
        if cluster.group == dag.root() or
           cluster.source == MeshPageCook.NoGroup or
           wanted[cluster.source] == 0
        {
            keptBytes += cluster.bytes
        }
    }

    var close: ClusterStreamRun
    streamClusters(ref dag, view, Swag.U64.Max, ref close)
    var resident = 0_u64
    for cluster in dag.clusters where cluster.resident
    {
        resident += cluster.bytes
    }

    Console.printf("close cluster stream: % clusters drawn (% bytes), % read in % clusters, % kept, % in the pages of the refined groups, % in all\n",
                   drawn.count,
                   drawnBytes,
                   close.bytesRead,
                   close.loads,
                   resident,
                   pages,
                   total)
    Swag.require(resident == keptBytes, "the close view kept clusters no group it refines holds")
    Swag.require(close.bytesRead == pages and resident < pages and drawnBytes < resident)

    // From nothing again, a plan reads at most one coarse cluster: the cut refines level by level.
    for ref cluster in dag.clusters
    {
        cluster.resident = false
    }

    var largest = 0_u64
    for cluster in dag.clusters
    {
        largest = Math.max(largest, cluster.bytes)
    }

    var slow: ClusterStreamRun
    streamClusters(ref dag, view, largest, ref slow)
    Swag.require(slow.steps > close.steps)

    // The camera slides along the surface: each plan reads what comes into view, and releases
    // what leaves it. Before the plan of a new view reads anything, its resident cut still
    // refines every group both views refine: the children of a refined group are resident in
    // view or not, so none the view reaches sends its region back to coarser products.
    var camera = pageTestCamera()
    var moving: ClusterStreamRun
    var before, after, holding: Array!{f32}
    var held   = 0_u64
    dag.cut(ref before, clusterViewOf(camera, 64, 1))
    for _ in 8
    {
        camera.target.x += 0.02
        let next = clusterViewOf(camera, 64, 1)
        dag.cut(ref after, next)
        holding.clear()
        holding.add(after.toSlice())
        dag.keepResident(ref holding, next.frustum)
        for value, group in after where value != 0 and before[group] != 0
        {
            Swag.require(holding[group] != 0, "a moving view sent a region refined before back to coarser products")
            held += 1
        }

        streamClusters(ref dag, next, Swag.U64.Max, ref moving)
        before.clear()
        before.add(after.toSlice())
    }

    Console.printf("moving cluster stream: 8 views, % bytes read in % clusters, % released, % refined groups held across views\n", moving.bytesRead, moving.loads, moving.releases, held)
    Swag.require(moving.loads > 0 and moving.releases > 0 and moving.bytesRead < total and held > 0)
}

// The classic levels may still load when the clusters start again: only the fallback itself is waited for.
func drawUntilFailed(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle)
{
    Threading.waitUntil("the clusters fall back", func|renderer, world, camera = ref camera, target|()->bool
    {
        expect renderer.render(world, deref camera, target, {0, 0, 0, 1})
        return (unwrap renderer.meshStreaming).meshes[0].clustersFailed
    })
}

// A dense static primitive chooses the cluster path when the camera sees only a part of it.
// From afar, the coarsest clusters cover the whole surface. Loading the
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
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        renderer.settings.shadows.enabled = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)

        // Clusters are released as soon as no view needs them, so that residency is exact.
        (unwrap renderer.meshStreaming).retention = 0

        drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).hasClusters)
        let mesh   = ref (unwrap renderer.meshStreaming).meshes[0]
        let dag    = ref mesh.clusters
        settleClusters(ref renderer, ref world, far, target)
        let coarse = renderer.meshStreamingStats()
        Swag.require(cameraDrawsPage(ref renderer) and coarse.drawnTriangles < mesh.levels[0].indexCount / 3)
        Swag.require(dag.groups.count > 2 and coarse.regions == dag.clusters.count)
        if run == 0
        {
            let index   = (unwrap mesh.pack).packIndex()
            var indices = 0_u64
            for cluster in dag.clusters where cluster.source == MeshPageCook.NoGroup
            {
                indices += cluster.indexCount
            }

            for cluster in dag.clusters
            {
                Swag.require(index.resourceKind(cluster.resource) == cast(u32, CookedSection.MeshClusters))
            }

            Swag.require(indices == scene.meshes[0].primitives[0].deferred.indexCount)
        }

        settleClusters(ref renderer, ref world, near, target)
        let close = renderer.meshStreamingStats()
        Swag.require(close.failed == 0 and not mesh.clustersFailed)
        Swag.require(close.drawnTriangles > 0 and close.drawnTriangles < mesh.levels[0].indexCount / 3)

        // The close view reads the clusters it draws, those standing in for them while they load,
        // and the other children of the groups it refines, never those of groups it does not.
        var total = 0_u64
        for cluster in dag.clusters
        {
            total += cluster.bytes
        }

        let read = close.loader.bytesRead - coarse.loader.bytesRead
        if run == 0
        {
            Console.printf("close cluster view: % triangles drawn in % clusters, % cluster bytes read of %, % clusters loaded, % released, classic finest level % bytes\n",
                           close.drawnTriangles,
                           close.drawnRegions,
                           read,
                           total,
                           close.loadedRegions - coarse.loadedRegions,
                           close.releasedRegions - coarse.releasedRegions,
                           mesh.levels[0].bytes)
        }

        var wanted: Array!{f32}
        dag.cut(ref wanted, clusterViewOf(near, 64, 1))
        var wantedBytes = 0_u64
        for group, number in dag.groups where wanted[number] > 0
        {
            wantedBytes += group.bytes
        }

        Swag.require(read <= wantedBytes, "the close view read more bytes than its refined groups hold")
        #static if #cfg == "release"
        {
            Swag.require(read <= ReleaseCloseViewBytes, "the close view exceeded the Release streaming budget")
        }

        Swag.require(close.residentRegions * 4 < dag.clusters.count)

        // Resident clusters share the buffers of the page pool: the shading pass binds each chunk
        // drawn once, and siblings that follow each other draw as one range.
        var drawnPages: HashTable!{u32, u32}
        var damaged = NoLevel
        for cluster, number in dag.clusters where cluster.slot != NoLevel
        {
            for level in renderer.meshPageDrawLevels where level == cluster.slot
            {
                discard drawnPages.findOrAdd(cluster.place.chunk)
                if cluster.group != dag.root()
                {
                    damaged = cast(u32, number)
                }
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
            Console.printf("close cluster view: % pool chunks drawn, % draw calls, % index buffers bound\n", drawnPages.count, draws, binds)
        }

        Swag.require(draws <= close.drawnRegions and binds == drawnPages.count)

        // The clusters of coarser groups are listed first. Corrupt a requested child
        // below the root so the classic base read cannot repair it before paging.
        let clusterDemand = (unwrap renderer.meshStreaming).clusterDemand.toSlice()
        let demand        = clusterDemand[0]
        let index         = (unwrap mesh.pack).packIndex()
        for load in clusterDemand
        {
            Swag.require(dag.clusters[load.cluster].group <= dag.clusters[demand.cluster].group)
        }

        Swag.require(damaged != NoLevel)
        let damagedChunk = index.resourceChunks(dag.clusters[damaged].resource).first

        var expected: Array!{bool}
        expected.resize(dag.clusters.count)
        for cluster, number in dag.clusters
        {
            expected[number] = cluster.resident
        }

        // Shrinking below the old pool chunk keeps classic geometry drawable while the
        // selected pages move to a smaller allocation.
        let settled = renderer.meshStreamingStats()
        var largest = 0_u64
        for cluster in dag.clusters where cluster.resident and cluster.group != dag.root()
        {
            largest = Math.max(largest, cluster.place.bytes)
        }

        let budget = close.memoryBudget
        let payload = settled.residentBytes - largest
        renderer.setMeshMemoryBudget(payload + cast(u64, ClusterPagePool.SpareWords) * 4)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        Swag.require(renderer.meshStreamingStats().drawnTriangles > 0)
        drawMeshesUntil(ref renderer, ref world, near, target, ref cameraDrawsPage)
        let tight = renderer.meshStreamingStats()
        Swag.require(tight.residentBytes <= payload and renderer.meshCommittedBytes() <= renderer.meshMemoryBudget)
        Swag.require(tight.residentRegions < settled.residentRegions and tight.releasedRegions > settled.releasedRegions)
        for cluster in dag.clusters where cluster.group == dag.root()
        {
            Swag.require(cluster.resident, "a tight budget evicted a child of the root")
        }

        renderer.setMeshMemoryBudget(0)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        let constrained = renderer.meshStreamingStats()
        Swag.require(constrained.residentRegions == 0 and constrained.drawnRegions == 0)
        Swag.require(constrained.drawnTriangles > 0)
        renderer.setMeshMemoryBudget(budget)
        settleClusters(ref renderer, ref world, near, target)

        // A read that fails for a moment sends the mesh to its classic levels, then it draws its clusters again. One that always
        // fails leaves it there.
        let regions = renderer.meshStreamingStats().residentRegions
        let meshes  = unwrap renderer.meshStreaming
        var missing: Streaming.MemorySource
        let child   = dag.groups[dag.root()].firstChild

        // Evicts the clusters, then makes the read that asks for cluster `number` again fail.
        func failRead(renderer: *Renderer, world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, missing: *Streaming.MemorySource, number: u32)
        {
            let budget = renderer.meshMemoryBudget
            renderer.setMeshMemoryBudget(0)
            expect renderer.render(world, camera, target, {0, 0, 0, 1})
            renderer.setMeshMemoryBudget(budget)
            let meshes  = unwrap renderer.meshStreaming
            let cluster = ref meshes.meshes[0].clusters.clusters[number]
            Swag.require(not cluster.resident)
            for _ in 100 where not cluster.request.isValid()
            {
                expect renderer.render(world, camera, target, {0, 0, 0, 1})
            }

            Swag.require(cluster.request.isValid() and not cluster.resident, "the evicted cluster is not read again")
            meshes.loader.release(cluster.request)
            cluster.request = meshes.loader.request({source: missing, resource: "none", size: 1})
            meshes.loader.waitFor(cluster.request)
        }

        failRead(ref renderer, ref world, near, target, ref missing, child)
        drawUntilFailed(ref renderer, ref world, near, target)
        expect renderer.render(ref world, near, target, {0, 0, 0, 1})
        Swag.require(not cameraDrawsPage(ref renderer) and renderer.meshStreamingStats().drawnTriangles > 0)
        drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Renderer)->bool => not (unwrap renderer.meshStreaming).meshes[0].clustersFailed)
        settleClusters(ref renderer, ref world, near, target)
        Swag.require(cameraDrawsPage(ref renderer) and renderer.meshStreamingStats().residentRegions == regions)
        Swag.require(mesh.clusterFailures == 0)
        for attempt in 4_u32
        {
            // The clusters start again without the one that failed.
            mesh.clusterFailures = attempt
            mesh.clusterFailed   = child
            failRead(ref renderer, ref world, near, target, ref missing, child)
            drawUntilFailed(ref renderer, ref world, near, target)
            Swag.require((mesh.clusterRetry != 0) == (attempt < MeshStreaming.ClusterRetries))
            mesh.clusterRetry   = 0
            mesh.clustersFailed = false
            settleClusters(ref renderer, ref world, near, target)
        }

        meshes.clusterRetries = false

        // A paused mesh keeps the pages it draws, wherever the camera goes, and reads no other.
        settleClusters(ref renderer, ref world, near, target)
        let running = renderer.meshStreamingStats()
        renderer.setMeshPriority(0, 0)
        for camera in [near, far, near]
        {
            for _ in 6
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            }
        }

        let paused = renderer.meshStreamingStats()
        Swag.require(cameraDrawsPage(ref renderer) and paused.drawnTriangles == running.drawnTriangles, "a paused mesh lost the clusters it drew")
        Swag.require(paused.residentRegions == running.residentRegions and paused.loader.bytesRead == running.loader.bytesRead)
        var elsewhere = near
        elsewhere.target = {-0.75, 0, 0.65}
        for _ in 6
        {
            expect renderer.render(ref world, elsewhere, target, {0, 0, 0, 1})
        }

        Swag.require(cameraDrawsPage(ref renderer) and renderer.meshStreamingStats().loadedRegions == running.loadedRegions, "a paused mesh read clusters")
        renderer.setMeshPriority(0, 1)
        settleClusters(ref renderer, ref world, elsewhere, target)
        Swag.require(renderer.meshStreamingStats().loadedRegions > running.loadedRegions, "a resumed mesh reads no cluster")
        settleClusters(ref renderer, ref world, near, target)

        // Moving the camera to another part of the mesh draws the ancestors that stay resident
        // while the new clusters load, then releases the former clusters.
        let moved = elsewhere
        expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
        Swag.require(cameraDrawsPage(ref renderer), "resident ancestors did not stand in for missing pages")
        settleClusters(ref renderer, ref world, moved, target)
        let resident = renderer.meshStreamingStats().residentRegions
        var combined = 0_u32
        for cluster, number in dag.clusters
        {
            expected[number] = expected[number] or cluster.resident
            if expected[number]
            {
                combined += 1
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

        // Temporary ancestors can bring the count to the target before the
        // requested clusters arrive. Wait for the exact union of both views.
        let bothArrived = func|renderer = ref renderer, world = ref world, views = ref views, dag, expected = ref expected, combined|()->bool
        {
            expect renderer.renderViews(world, deref views)
            if renderer.meshStreamingStats().residentRegions != combined
            {
                return false
            }

            for cluster, number in dag.clusters where cluster.resident != (deref expected)[number]
            {
                return false
            }

            return true
        }

        Threading.waitUntil("the clusters of both views arrive", bothArrived)
        settleClusters(ref renderer, ref world, moved, target)
        Swag.require(renderer.meshStreamingStats().residentRegions == resident)

        // Retained, the clusters a view no longer needs stay resident a while: coming back reads
        // nothing.
        (unwrap renderer.meshStreaming).retention = MeshStreaming.RetainedPlans
        settleClusters(ref renderer, ref world, near, target)
        settleClusters(ref renderer, ref world, moved, target)
        for _ in MeshStreaming.RetainedPlans + 1
        {
            expect renderer.render(ref world, moved, target, {0, 0, 0, 1})
        }

        let away = renderer.meshStreamingStats()
        settleClusters(ref renderer, ref world, near, target)
        let back = renderer.meshStreamingStats()
        Swag.require(back.loader.bytesRead == away.loader.bytesRead and back.loadedRegions == away.loadedRegions, "a view coming back read its clusters again")

        // Out of view for longer than that, they stay too, as nothing else needs their room.
        var behind = near
        behind.target = {0, 0, 1000}
        for _ in MeshStreaming.RetainedPlans + 8
        {
            expect renderer.render(ref world, behind, target, {0, 0, 0, 1})
        }

        settleClusters(ref renderer, ref world, near, target)
        let returned = renderer.meshStreamingStats()
        Swag.require(returned.loader.bytesRead == back.loader.bytesRead and returned.loadedRegions == back.loadedRegions, "a mesh that left the view read its clusters again")
        (unwrap renderer.meshStreaming).retention = 0

        renderer.setMeshLevelError(1)
        settleClusters(ref renderer, ref world, far, target)
        Swag.require(cameraDrawsPage(ref renderer))
        for cluster in dag.clusters
        {
            Swag.require(cluster.resident == (cluster.group == dag.root()) and not cluster.request.isValid())
        }

        if run == 1
        {
            damagedPath   = mesh.cookPath
            damagedOffset = index.chunk(damagedChunk).fileOffset
        }
    }

    // Break the compressed frame magic or the raw page's counts, after closing the mapped pack.
    var bytes = expect File.readAllBytes(damagedPath.toString())
    Memory.set(bytes.storage() + damagedOffset, 0, 4)
    discard expect File.writeAllBytes(damagedPath.toString(), bytes.toSlice())
    scope
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        renderer.settings.shadows.enabled = false
        renderer.setMeshLevelFade(0)
        expect renderer.upload(ref scene)
        drawUntilFailed(ref renderer, ref world, near, target)

        // The classic levels come from the same damaged page, so that the mesh is cooked again. Its new pack holds the same
        // hierarchy: the clusters draw once more.
        drawMeshesUntil(ref renderer, ref world, near, target, func(renderer: *Renderer)->bool => not (unwrap renderer.meshStreaming).meshes[0].clustersFailed)
        settleClusters(ref renderer, ref world, near, target)
        Swag.require(cameraDrawsPage(ref renderer), "the repaired pack left the clusters disabled")
        Swag.require((unwrap renderer.cookCache).stats().published == 1 and renderer.meshStreamingStats().failed == 0)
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

    // The lists as the passes recorded them, held by the frame's slot.
    let held   = ref renderer.frameSlots[renderer.frameSlot]
    var result = 0_u64
    for index in renderer.shadows.viewCount
    {
        for key in held.shadowKeys[index * 3]
        {
            // The casters follow the draws of the camera, and keep their state apart from theirs.
            let draw  = key & Renderer.DrawIndexMask
            let level = draw < held.pipelines.count ? held.pipelines[draw].level : held.casterDraws[draw - held.pipelines.count].level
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
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    renderer.setMeshLevelFade(0)
    expect renderer.upload(ref scene)
    (unwrap renderer.meshStreaming).retention = 0

    let near = pageTestCamera()
    var far  = near
    far.distance = 100
    drawMeshesUntil(ref renderer, ref world, far, target, func(renderer: *Renderer)->bool => (unwrap renderer.meshStreaming).hasClusters)
    let dag     = ref (unwrap renderer.meshStreaming).meshes[0].clusters
    var classic = 0_u64
    Swag.require(shadowClusterTriangles(ref renderer, dag, ref classic) == 0 and classic > 0, "a far caster cut its hierarchy")

    // Close to the surface, the cascades cut the hierarchy, and their clusters stay resident.
    settleClusters(ref renderer, ref world, near, target)
    expect renderer.render(ref world, near, target, {0, 0, 0, 1})
    classic = 0
    let clustered = shadowClusterTriangles(ref renderer, dag, ref classic)
    let finest    = (unwrap renderer.meshStreaming).meshes[0].levels[0].indexCount / 3
    Console.printf("close shadow casters: % triangles in % views, % from clusters\n", renderer.shadowTriangles, renderer.shadows.viewCount, clustered)
    Swag.require(clustered > 0, "no caster cut the hierarchy")
    Swag.require(renderer.shadowTriangles < finest * renderer.shadows.viewCount)

    // The shadow views alone keep their clusters: without them the plan releases those they needed.
    var needed: Array!{bool}
    for cluster in dag.clusters
    {
        needed.add(cluster.resident)
    }

    renderer.setMeshShadowLevelError(1e6)
    settleClusters(ref renderer, ref world, near, target)
    var released = false
    for cluster, number in dag.clusters
    {
        Swag.require(not cluster.resident or needed[number], "a cluster loaded without a view needing it")
        released = released or (needed[number] and not cluster.resident)
    }

    Swag.require(released, "the shadow views did not hold clusters of their own")
}

// Changing source IDs must not change local vertex order, even when
// neighbouring indices become far apart and the local lookup collides.
#test
{
    let sphere = icosphere(4)
    var compact, scattered: Primitive
    compact.positions.add(sphere.positions.toSlice())
    compact.normals.add(sphere.positions.toSlice())
    compact.indices.add(sphere.indices.toSlice())

    const Slots = 8192_u32
    Swag.require(sphere.positions.count < Slots)
    scattered.positions.resize(Slots)
    scattered.normals.resize(Slots)
    for point, index in sphere.positions
    {
        let slot = (index * 251 + 137) % Slots
        scattered.positions[slot] = point
        scattered.normals[slot]   = point
    }

    for index in sphere.indices
    {
        scattered.indices.add((index * 251 + 137) % Slots)
    }

    let expected = cookClusters(ref compact)
    let actual   = cookClusters(ref scattered)
    Swag.require(expected.groups.count > 1 and expected.parts.count == actual.parts.count)
    Swag.require(sameBytes(MeshPageCook.descriptorOf(expected).toSlice(), MeshPageCook.descriptorOf(actual).toSlice()))
    for part, index in expected.parts
    {
        Swag.require(sameBytes(part.toSlice(), actual.parts[index].toSlice()))
    }
}

// Three source IDs start in the final slot. Linear probing must wrap
// around, and subsequent hits must reuse the original colors and IDs.
#test
{
    var shape: Primitive
    for index in 65536_u32 where (Hash.hash32(index) & 1023) == 1023
    {
        shape.indices.add(index)
        if shape.indices.count == 3
        {
            break
        }
    }

    Swag.require(shape.indices.count == 3)
    shape.positions.resize(shape.indices[2] + 1)
    shape.colors.resize(shape.positions.count)

    // Exact centers keep both rotations in the same Morton cell.
    const Points: [3] Vector3 = [{0, 0, 0}, {3, 0, 0}, {0, 3, 0}]
    for index, corner in shape.indices
    {
        shape.positions[index] = Points[corner]
        shape.colors[index]    = Vector4{cast(f32, corner) * 0.25, 0, 0, 1}
    }

    let repeat: [3] u32 = [shape.indices[2], shape.indices[0], shape.indices[1]]
    shape.indices.add(repeat)
    let cooked = cookClusters(ref shape)
    Swag.require(cooked.parts.count == 1)
    let geometry = expect ClusterPage.decode(cooked.parts[0].toSlice())
    let view     = geometry.view()
    const Expected: [6] u32 = [0, 1, 2, 2, 0, 1]
    Swag.require(view.vertices.count == 3 and view.indices == Expected[0 to])
    Swag.require(view.hasColors and view.extras.count == 12)
    for vertex, index in view.vertices
    {
        Swag.require(vertex.position == Points[index])
        Swag.require(view.extras[index * 4] == cast(f32, index) * 0.25)
    }
}

// Existing pages consume memory without delaying new reads. The suffix remains available for eviction.
#test
{
    var planner: ClusterPlanner
    planner.entries.add({bytes: 8, resident: true, needsDrop: true})
    planner.entries.add({bytes: 8})
    planner.entries.add({bytes: 8, resident: true, needsDrop: true})
    planner.select(16)
    Swag.require(planner.kept == 1 and planner.order[0] == 1)
    Swag.require(planner.drop == 1 and planner.order.toSlice() == [1, 2])
}

// Page payloads can fit the budget while their aligned pool runs do not. In that case the
// plan must retire an old page to admit the current view instead of leaving its read pending.
#test
{
    var wanted = MeshCluster{bytes: 65, uploadReady: true}
    var old = MeshCluster{resident: true, place: {words: {0, 16}, bytes: 1}}
    Swag.require(clusterRunBytes(ref wanted) == 128)
    Swag.require(clusterRunBytes(ref old) == 64)

    var source: Streaming.Pack.Source
    var mesh = StreamedMesh{pack: ref source}
    var planner: ClusterPlanner
    planner.entries.add(captureCluster({priority: 1}, ref mesh, ref wanted))
    planner.entries.add(captureCluster({}, ref mesh, ref old))
    planner.select(128)
    Swag.require(planner.kept == 1 and (planner.order[0] & 0xFFFF_FFFF) == 0)
    Swag.require(planner.drop == 1 and planner.order.count == 2 and (planner.order[1] & 0xFFFF_FFFF) == 1,
                 "an old page must leave for the aligned run")
}

// The resident root of a mesh out of view stays when the detail in view could fill the pool: the mesh
// would draw its classic levels when it comes back. A root that takes more than it leaves the view goes.
#test
{
    for heavy in [false, true]
    {
        var planner: ClusterPlanner
        planner.entries.add({load: {mesh: 0, priority: 1}, bytes: 1_600, rank: 0})
        planner.entries.add({load: {mesh: 1}, bytes: heavy ? 801_u64 : 800_u64, rank: 1, rootPages: 1, needsRoot: true,
                             resident: true, needsDrop: true})
        planner.select(1_600)
        Swag.require(planner.kept == (heavy ? 1 : 0))
        Swag.require(planner.retired.count == (heavy ? 1 : 0))
    }
}

// An abandoned read leaves before the loads of the plan. The resident pages it replaces follow, the
// least needed first, so that they can go one by one as the new ones arrive.
#test
{
    var planner: ClusterPlanner
    planner.entries.add({load: {cluster: 0}, bytes: 16, rank: 0})
    planner.entries.add({load: {cluster: 1}, bytes: 8, rank: 1, resident: true, needsDrop: true})
    planner.entries.add({load: {cluster: 2}, bytes: 8, rank: 2, resident: true, needsDrop: true})
    planner.entries.add({load: {cluster: 3}, bytes: 8, rank: 3, needsDrop: true})
    planner.select(16)
    var clusters: [4] u32
    for key, index in planner.order
    {
        clusters[index] = planner.entries[key & 0xFFFF_FFFF].load.cluster
    }

    Swag.require(planner.kept == 1 and planner.urgent == 2 and planner.order.count == 4)
    Swag.require(clusters == [0, 3, 2, 1], "the drops of a plan are out of order")
}

// A fitting root can start before thousands of rejected cold pages. Those pages hold no
// reads, uploads or resident memory for the device thread to retire.
#test
{
    const ColdPages = 32_000
    var planner: ClusterPlanner
    planner.entries.reserve(ColdPages + 1)
    for index in ColdPages + 1
    {
        planner.entries.add({load: {cluster: cast(u32, index)}, bytes: 8})
    }

    planner.select(8)
    Swag.require(planner.kept == 1 and planner.order[0] == 0)
    Swag.require(planner.drop == planner.order.count, "cold pages delayed the fitting root")

    // Rejected work with a live read or upload must still pass through device retirement.
    planner.entries[1].needsDrop = true
    planner.entries[ColdPages].needsDrop = true
    planner.select(8)
    Swag.require(planner.drop == 1 and planner.order.toSlice() == [0, 1, ColdPages])
}

// The cone of a cluster encloses the triangles its page decodes to: snapped to the grid, a thin triangle can face the other way.
#test
{
    var vertices: [3] Vertex
    vertices[1].position = {10, 1.49, 0}
    vertices[2].position = {20, 2.51, 0}
    let view    = GeometryView{vertices: vertices}
    let source  = MeshPageCook.normalCone(view, [0, 1, 2], {exactPositions: true})
    let decoded = MeshPageCook.normalCone(view, [0, 1, 2], {positionExponent: 0})
    Swag.require(source.z == -1 and decoded.z == 1, "the cone does not follow the decoded triangle")
}

private impl Renderer
{
    mtd keepPreviousClustersForTest(streaming: *MeshStreaming)
    {
        .keepPreviousClusters(streaming)
    }
}

// Retiring a long cut is spread over several plans, but a cluster that holds nothing leaves the demand at once: kept, it would be
// read for a view that no longer needs it.
#test
{
    var device: RecordingDevice
    var renderer  = expect Renderer.create(ref device, {quality: .Reference})
    let streaming = MeshStreaming.create(null, false)
    defer MeshStreaming.close(streaming)
    var planner: MeshPlanner
    streaming.planner = ref planner
    defer streaming.planner = null
    streaming.plans     = 10
    streaming.retention = 100
    streaming.meshes.resize(1)
    let dag = ref streaming.meshes[0].clusters
    dag.clusters.resize(100)
    for ref cluster, number in dag.clusters
    {
        cluster.slot     = NoLevel
        cluster.resident = number == 70
        if cluster.resident
        {
            streaming.trackCluster({mesh: 0, cluster: cast(u32, number)}, cluster)
        }
    }

    renderer.keepPreviousClustersForTest(streaming)
    Swag.require(streaming.clusterDemand.count == 1 and streaming.clusterDemand[0].cluster == 70)
    for cluster, number in dag.clusters
    {
        Swag.require(cluster.isWanted(streaming.plans) == (number == 70) and (cluster.liveIndex != 0) == (number == 70))
    }
}

// Only already resident detail may survive a partial retention scan.
#test
{
    var planner: ClusterPlanner
    planner.entries.add({load: {0, 1, 0}, bytes: 32, needsRoot: true, resident: true, needsDrop: true})
    planner.entries.add({load: {0, 2, 0}, bytes: 32, needsRoot: true})
    planner.select(64)
    Swag.require(planner.order.isEmpty())
    planner.select(31)
    Swag.require(planner.kept == 0 and planner.retired.count == 1)
}

// The pages of the virtual shadow maps cut their casters coarser until what the views ask for fits,
// and finer again only when four times as much would.
#test
{
    const Latency = 3_u32
    const Window  = MeshStreaming.RetainedPlans
    var scale: ClusterShadowScale
    scale.observe(1000, 100, 1, Latency)
    Swag.require(scale.scale == 1, "the demand of a former scale counted")
    scale.observe(1000, 100, 3, Latency)
    Swag.require(scale.scale == 2)
    scale.observe(1000, 100, 5, Latency)
    Swag.require(scale.scale == 2, "a change did not wait for its own demand")

    // One level that needs the room keeps the scale, whatever the others ask for.
    scale.observe(80, 100, 6, Latency)
    scale.observe(10, 100, 3 + Window, Latency)
    Swag.require(scale.scale == 2)
    scale.observe(25, 100, 4 + Window * 2, Latency)
    Swag.require(scale.scale == 1)

    // The scale stays between the setting and the reach of the filter.
    scale.observe(0, 100, 5 + Window * 3, Latency)
    Swag.require(scale.scale == 1)
    for turn in 8_u32
    {
        scale.observe(1000, 100, 1000 + turn * Latency, Latency)
    }

    Swag.require(scale.scale == ClusterShadowScale.Largest)
    scale.observe(0, 0, 5000, Latency)
    Swag.require(scale.scale == ClusterShadowScale.Largest, "a pool without room measured the shadows")

    // Only the pages follow the scale: the cut, the classic levels and their demand all read it.
    var view: ShadowView
    view.viewProjection = Matrix4x4.createIdentity()
    view.tile           = {0, 0, 128}
    view.casterScale    = 4
    let full = Renderer.shadowTexels(ref view).pixels
    view.paged = true
    Swag.require(full > 0 and Renderer.shadowTexels(ref view).pixels == full / 4)
}

// Missing camera feedback must not submit an isolated slice of a resident
// hierarchy as fresh admission work when the full cache fits.
#test
{
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let streaming = MeshStreaming.create(null, false)
    defer Memory.delete(streaming)
    streaming.meshes.resize(1)
    let mesh = ref streaming.meshes[0]
    mesh.priority = 1
    mesh.clusters.clusters.resize(1)
    let page = ref mesh.clusters.clusters[0]
    page.resident = true
    streaming.trackCluster({0, 0}, page)
    streaming.resetClusterDemand()
    renderer.keepPreviousClusters(streaming, true)
    Swag.require(streaming.clusterDemand.isEmpty() and page.resident)
    streaming.resetClusterDemand()
    renderer.keepPreviousClusters(streaming, false)
    Swag.require(streaming.clusterDemand.count == 1)
}

// Cold demand has no page to retire. Keep live reads, transfers and resident pages
// across both a normal admission and a batch that does not reach admission.
#test
{
    const ColdPages = 32_000_u32
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let streaming = MeshStreaming.create(null, false)
    defer Memory.delete(streaming)
    streaming.retention = 8
    streaming.meshes.resize(1)
    let mesh = ref streaming.meshes[0]
    mesh.clusters.clusters.resize(ColdPages + 3)
    let pages = mesh.clusters.clusters.toSlice()
    pages[ColdPages].resident = true
    pages[ColdPages + 1].request = streaming.loader.request({decode: func(_: *Streaming.DecodeContext) {}})
    pages[ColdPages + 2].uploadSequence = 1
    for page in ColdPages until ColdPages + 3
    {
        streaming.trackCluster({0, page}, ref pages[page])
    }

    for page in ColdPages + 3
    {
        streaming.addClusterDemand([MeshClusterDemand{0, page, 1}])
    }

    streaming.resetClusterDemand()
    Swag.require(streaming.liveClusters.count == 3)
    Swag.require(not pages[0].isWanted(streaming.plans) and pages[0].liveIndex == 0)
    streaming.wantCluster(0, 0, 0.5)
    Swag.require(streaming.clusterDemand.count == 1 and pages[0].priority == 0.5)

    streaming.resetClusterDemand()
    renderer.keepPreviousClusters(streaming)
    Swag.require(streaming.clusterDemand.count == 3)
    for load in streaming.clusterDemand
    {
        Swag.require(load.cluster >= ColdPages and pages[load.cluster].isWanted(streaming.plans))
    }
}

// The retirement cursor continues through old work even when fresh frames keep arriving.
#test
{
    const Pages = 640_u32
    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let streaming = MeshStreaming.create(null, false)
    defer Memory.delete(streaming)
    var planner: MeshPlanner
    streaming.planner = ref planner
    defer streaming.planner = null
    streaming.meshes.resize(1)
    streaming.untimed   = true
    streaming.retention = 1
    let mesh = ref streaming.meshes[0]
    mesh.clusters.clusters.resize(Pages)
    let pages = mesh.clusters.clusters.toSlice()
    for ref page, index in pages
    {
        page.request = streaming.loader.request({decode: func(_: *Streaming.DecodeContext) {}})
        streaming.trackCluster({0, cast(u32, index)}, page)
        streaming.wantCluster(0, cast(u32, index), 1)
    }

    streaming.resetClusterDemand()
    for index in Pages
    {
        streaming.wantCluster(0, index, 1)
    }

    renderer.keepPreviousClusters(streaming)
    Swag.require(not streaming.retirementPending and streaming.retiringCount == 0)

    streaming.resetClusterDemand()
    renderer.keepPreviousClusters(streaming)
    Swag.require(streaming.retirementPending and streaming.retiringCount == Pages - 32)
    Swag.require(not pages[Pages - 32].holdsResources() and pages[Pages - 33].holdsResources())

    // An independent plan can drop one of the pages that the cursor has yet to visit.
    renderer.dropMeshCluster(streaming, 0, 100)
    Swag.require(streaming.retiringCount == Pages - 33 and not pages[100].holdsResources())

    for _ in 24
    {
        streaming.resetClusterDemand()
        streaming.wantCluster(0, 0, 1)
        renderer.keepPreviousClusters(streaming)
    }

    Swag.require(not streaming.retirementPending)
    for page, index in pages
    {
        Swag.require(page.holdsResources() == (index == 0) and (page.liveIndex != 0) == (index == 0))
    }

    Swag.require(streaming.clusterDemand.count == 1 and streaming.clusterDemand[0].cluster == 0)
}

// A queued cluster follows new demand while a classic cut keeps its own priority on the same read.
#test
{
    var source: FakeSource
    source.add("blocker", "b")
    source.add("other", "o")
    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.addRaw(7, "first", [cast([..] const u8, "a")], [], 1)
    writer.addRaw(7, "second", [cast([..] const u8, "z")], [], 1)
    let bytes = writer.finish()
    source.add("clusters.pack", cast(string, bytes.toSlice()))
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    let streaming = MeshStreaming.create(null, false)
    defer
    {
        streaming.loader.abandon()
        source.flush()
        Memory.delete(streaming)
    }

    streaming.loader = Streaming.Loader.create({manual: true, maxReadsInFlight: 1})
    streaming.meshes.resize(1)
    let mesh = ref streaming.meshes[0]
    mesh.stage = .Levels
    let pack = Memory.new!{Streaming.Pack.Source}()
    pack.open(index, "clusters.pack", ref source, localCook: true)
    mesh.pack = pack
    mesh.clusters.clusters.add({resource: index.find("first"), bytes: 1, priority: 32})
    mesh.clusters.clusters.add({resource: index.find("second"), bytes: 1, priority: 1})
    let first  = ref mesh.clusters.clusters[0]
    let second = ref mesh.clusters.clusters[1]
    let loader = ref streaming.loader
    let blocker = loader.request({source: ref source, resource: "blocker", size: 1})
    var delivered: Array!{Streaming.Request}
    loader.pump(ref delivered)
    Swag.require(loader.state(blocker) == .Reading and source.heldCount() == 1)

    var spent = 0_u64
    // Neither an absent hierarchy nor a root waiting for its last page
    // allows a read of the detail page, even with a free request slot.
    renderer.pumpMeshCluster(streaming, mesh, {0, 0}, ref spent)
    Swag.require(not first.request.isValid() and not spent)
    mesh.clusters.groups.add({childCount: 1})
    mesh.clusters.groups.add({firstChild: 1, childCount: 1})
    second.group = 1
    renderer.pumpMeshCluster(streaming, mesh, {0, 0}, ref spent)
    Swag.require(not first.request.isValid() and not spent)

    // Both pages belong to the same root for the priority checks below.
    mesh.clusters.groups.resize(1)
    mesh.clusters.groups[0].childCount = 2
    second.group = 0
    renderer.pumpMeshCluster(streaming, mesh, {0, 0}, ref spent)
    renderer.pumpMeshCluster(streaming, mesh, {0, 1}, ref spent)
    let classic = requestMeshCluster(loader, pack, first, MeshStreaming.CoarsePriority + 3, "Classic cut")
    let other = loader.request({source: ref source, resource: "other", size: 1, priority: MeshStreaming.CoarsePriority + 2})
    Swag.require(loader.stats().coalesced == 1 and loader.state(first.request) == .Queued and loader.state(second.request) == .Queued)

    let unchanged = first.requested
    first.priority = 34
    renderer.pumpMeshCluster(streaming, mesh, {0, 0}, ref spent)
    Swag.require(first.requested == unchanged)

    first.priority = 1
    second.priority = 32
    renderer.pumpMeshCluster(streaming, mesh, {0, 0}, ref spent)
    renderer.pumpMeshCluster(streaming, mesh, {0, 1}, ref spent)
    source.advance()
    loader.pump(ref delivered)
    Console.printf("cluster read after priority reversal: first %, second %\n", loader.state(first.request), loader.state(second.request))
    Swag.require(loader.state(second.request) == .Reading and loader.state(first.request) == .Queued)

    source.advance()
    loader.pump(ref delivered)
    Swag.require(loader.state(first.request) == .Reading and loader.state(classic) == .Reading and loader.state(other) == .Queued)
    source.advance()
    loader.pump(ref delivered)
    Swag.require(loader.state(first.request) == .Ready and loader.state(classic) == .Ready and loader.state(other) == .Reading)
}

// A partial root cannot provide coverage. Spend the room on a complete independent root.
#test
{
    const LargePage = 4096_u64
    const SmallPage = 2048_u64
    var payload: Array!{u8}
    payload.resize(LargePage)
    var writer = Streaming.Pack.Writer.create(7, 42)
    writer.addRaw(7, "root-left", [payload.toSlice()], [], 1)
    writer.addRaw(7, "root-right", [payload.toSlice()], [], 1)
    writer.addRaw(7, "small", [payload.toSlice()[0 until SmallPage]], [], 1)
    let bytes = writer.finish()
    let index = expect Streaming.Pack.Index.parse(bytes.toSlice())

    for dependent in [false, true]
    {
        var source: FakeSource
        source.add("roots.pack", cast(string, bytes.toSlice()))
        var device: RecordingDevice
        var renderer = expect Renderer.create(ref device, {quality: .Reference})
        let streaming = MeshStreaming.create(null, false)
        // FakeSource is advanced by this test, so submit its reads on this thread.
        streaming.loader = Streaming.Loader.create({manual: true})
        defer
        {
            streaming.loader.abandon()
            source.flush()
            Memory.delete(streaming)
        }

        streaming.meshes.resize(dependent ? 1 : 2)
        for ref mesh in streaming.meshes
        {
            mesh.stage = .Levels
            mesh.priority = 1
            let pack = Memory.new!{Streaming.Pack.Source}()
            pack.open(index, "roots.pack", ref source, localCook: true)
            mesh.pack = pack
        }

        let first = ref streaming.meshes[0].clusters
        if dependent
        {
            first.groups.add({firstChild: 2, childCount: 1, poolBytes: SmallPage})
        }

        first.groups.add({firstChild: 0, childCount: 2, poolBytes: 2 * LargePage})
        first.clusters.add({resource: index.find("root-left"), bytes: LargePage, group: first.root()})
        first.clusters.add({resource: index.find("root-right"), bytes: LargePage, group: first.root()})
        let smallMesh = dependent ? 0_u32 : 1_u32
        let smallPage = dependent ? 2_u32 : 0_u32
        let small = ref streaming.meshes[smallMesh].clusters
        if not dependent
        {
            small.groups.add({firstChild: 0, childCount: 1, poolBytes: SmallPage})
        }

        small.clusters.add({resource: index.find("small"), bytes: SmallPage, group: 0})
        streaming.wantCluster(0, 0, 10)
        streaming.wantCluster(0, 1, 10)
        streaming.wantCluster(smallMesh, smallPage, 1)
        var spent = 0_u64
        expect renderer.pumpMeshClusters(streaming, LargePage + SmallPage, ref spent, {})
        Console.printf("cluster root admission: dependent %, big first %, big second %, small %\n",
                       dependent, first.clusters[0].request.isValid(), first.clusters[1].request.isValid(),
                       small.clusters[smallPage].request.isValid())
        Swag.require(not first.clusters[0].request.isValid() and not first.clusters[1].request.isValid())
        Swag.require(small.clusters[smallPage].request.isValid() == not dependent)
    }
}

// A single oversized root does not spend the remaining space or enable its descendants.
#test
{
    const KiB = 1024_u64
    for dependent in [false, true]
    {
        var planner: ClusterPlanner
        planner.entries.add({load: {mesh: 0, priority: 2}, bytes: 80 * KiB,
                             rank: 0, rootPages: 1, needsRoot: true})
        planner.entries.add({load: {mesh: dependent ? 0_u32 : 1_u32, cluster: 1, priority: 1},
                             bytes: 16 * KiB, rank: 1, rootPages: dependent ? 0_u32 : 1_u32, needsRoot: true})
        planner.select(64 * KiB)
        Swag.require(planner.kept == (dependent ? 0 : 1))
        if not dependent
        {
            Swag.require((planner.order[0] & 0xFFFF_FFFF) == 1)
        }

        planner.select(96 * KiB)
        Swag.require(planner.kept == 2)
    }
}
