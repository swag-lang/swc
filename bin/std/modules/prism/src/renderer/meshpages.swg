#global internal

using Core, Core.Math, Assets

// A cluster of the hierarchy of a dense primitive, as its pack lists it.
struct MeshCluster
{
    bounds:     Bounds
    source:     u32     // Group that produced it; `MeshPageCook.NoGroup` for the original surface.
    group:      u32     // Group it is a child of, whose page holds it.
    indexCount: u32
    part:       Streaming.Pack.Range     // Its geometry in the page of its group.
    slot:       u32 = NoLevel            // Entry in Renderer.meshLevels.
}

// A group of the hierarchy: the clusters it merged are its children, read as one page.
struct MeshClusterGroup
{
    center:      Vector3     // Sphere enclosing those of the groups below it, for a cut deciding each group alone.
    radius:      f32
    bounds:      Bounds     // Box of its children, where the clusters it produced lie.
    error:       f32        // Error of the clusters it produced, in the primitive's local units.
    firstChild:  u32
    childCount:  u32
    firstParent: u32     // Groups its products are children of, in `MeshClusterDag.parents`.
    parentCount: u32
    resource:    u32      // Its page in the pack.
    bytes:       u64      // Bytes of its page.
    resident:    bool     // Whether all its children are on the GPU.
    wanted:      bool     // Whether a view of the current batch refines it.
    planned:     bool     // Whether the memory plan of the last batch kept it.
    priority:    f32
    request:     Streaming.Request
    place:       ClusterPagePlace     // Where its page lies in the page pool, when the pool holds it.
}

// How one view measures the hierarchy of one instance.
struct MeshClusterView
{
    frustum:   Frustum3     // In the primitive's local space.
    transform: Matrix4x4
    eye:       Vector3     // Point a camera measures distances from.
    depth:     Vector4     // For a shadow view, the distance of a point `p` is its clip w, `dot(p, depth.xyz) + depth.w`.
    shadow:    bool        // Whether distances are measured along `depth` rather than from `eye`.
    pixels:    f32         // Pixels or texels a unit at a distance of one covers.
    scale:     f32         // Largest scale of `transform`.
    error:     f32         // Pixels the error of a drawn cluster may cover; zero for the finest.
    resident:  bool        // Whether only groups whose page is resident are refined.
}

impl MeshClusterView
{
    // Returns the distance from the view of the nearest point of `box`, in world space.
    mtd const nearest(box: Bounds)->f32
    {
        if .shadow
        {
            let low  = Vector3{.depth.x * box.min.x, .depth.y * box.min.y, .depth.z * box.min.z}
            let high = Vector3{.depth.x * box.max.x, .depth.y * box.max.y, .depth.z * box.max.z}
            return Math.min(low.x, high.x) + Math.min(low.y, high.y) + Math.min(low.z, high.z) + .depth.w
        }

        let point = Bounds3{min: box.min, max: box.max}.closestPoint(.eye)
        return (point - .eye).length()
    }
}

// The cluster hierarchy of a dense primitive: groups finest first, the root last.
//
// A cut draws each cluster whose parent group is refined and whose producing group is not. A group
// is refined when the error of what it produced covers more than the view allows where its
// children lie, or when a group below it is refined, and its page is resident when that is asked.
// The refined groups are thus closed toward the root: the products of a group never show beside
// its children, and the cut is watertight wherever residency stops it. Each group is measured
// on its own children, not on the sphere enclosing those below it, which grows faster than the
// surface a group covers and would refine coarse groups far from what the view needs.
struct MeshClusterDag
{
    groups:   Array!{MeshClusterGroup}
    clusters: Array!{MeshCluster}
    parents:  Array!{u32}
}

// Demand of a shadow view for the page of a group.
struct MeshPageDemand
{
    mesh:     u32
    group:    u32
    priority: f32
}

// A group page the views of a batch refine.
struct MeshPageLoad
{
    mesh:  u32
    group: u32
    load:  bool     // Whether the memory plan keeps it.
}

impl MeshClusterDag
{
    // Highest priority of a page, that of the root, which every cut needs.
    const RootPriority = 1e30_f32

    mtd const isEmpty()->bool => .groups.isEmpty()

    mtd const root()->u32 => cast(u32, .groups.count - 1)

    mtd const parentsOf(group: u32)->[..] const u32
    {
        let entry = .groups[group]
        return .parents.toSlice()[entry.firstParent until entry.firstParent + entry.parentCount]
    }

    // Returns the screen pixels the error of what `group` produced covers at the point of its
    // children nearest to the eye, or zero when its children are out of view.
    mtd const projectedError(group: MeshClusterGroup, view: MeshClusterView)->f32
    {
        if not view.frustum.intersects({min: group.bounds.min, max: group.bounds.max})
        {
            return 0
        }

        let nearest = view.nearest(group.bounds.transformed(view.transform))
        return group.error * view.pixels * view.scale / Math.max(nearest, 0.0001)
    }

    // Fills `refine` with, for each group, the screen pixels whose error makes the cut refine it,
    // the largest of its own and of the groups below it, and zero when the cut does not refine it.
    mtd const cut(refine: *Array!{f32}, view: MeshClusterView)
    {
        refine.resize(.groups.count)
        for ref value in deref refine
        {
            deref value = 0
        }

        // What each group asks, finest first, raises every group its products belong to.
        let root = .root()
        for group, number in .groups
        {
            var value = refine[number]
            if number == root
            {
                value = RootPriority
            }
            else
            {
                let projected = .projectedError(group, view)
                if projected > view.error
                {
                    value = Math.max(value, projected)
                }
            }

            refine[number] = value
            if value > 0
            {
                for parent in .parentsOf(cast(u32, number))
                {
                    refine[parent] = Math.max(refine[parent], value)
                }
            }
        }

        // A group whose page or one of whose parents is missing stays coarse; parents first.
        if not view.resident
        {
            return
        }

        for index in .groups.count
        {
            let number = root - cast(u32, index)
            if refine[number] == 0
            {
                continue
            }

            var refined = .groups[number].resident
            for parent in .parentsOf(number) where refine[parent] == 0
            {
                refined = false
            }

            if not refined
            {
                refine[number] = 0
            }
        }
    }

    // Adds to `output` the clusters a cut draws inside `frustum`, and returns their indices.
    mtd const drawn(refine: [..] const f32, frustum: Frustum3, output: *Array!{u32})->u64
    {
        var result = 0_u64
        for group, number in .groups where refine[number] > 0
        {
            for index in group.firstChild until group.firstChild + group.childCount
            {
                let cluster = ref .clusters[index]
                if cluster.source != MeshPageCook.NoGroup and refine[cluster.source] > 0
                {
                    continue
                }

                if frustum.intersects({min: cluster.bounds.min, max: cluster.bounds.max})
                {
                    output.add(cast(u32, index))
                    result += cluster.indexCount
                }
            }
        }

        return result
    }
}

// Reads the cluster hierarchy of a pack whose primitive holds `indexCount` indices; empty when
// the pack has none, or when anything in it is inconsistent.
func readMeshClusters(pack: *const Streaming.Pack.Index, indexCount: u32)->MeshClusterDag
{
    let resource = pack.find(MeshPageCook.Resource)
    if resource == Streaming.Pack.NoResource or pack.resourceKind(resource) != cast(u32, CookedSection.MeshClusters)
    {
        return {}
    }

    let descriptor = pack.descriptor(resource)
    if descriptor.count < #sizeof(CookedClusterHead)
    {
        return {}
    }

    var head: CookedClusterHead
    Memory.copy(ref head, descriptor.buffer, #sizeof(CookedClusterHead))
    let groupBytes   = cast(u64, head.groups) * #sizeof(CookedClusterGroup)
    let clusterBytes = cast(u64, head.clusters) * #sizeof(CookedCluster)
    if head.version != MeshPageCook.LayoutVersion or
       head.reserved != 0 or
       head.groups == 0 or
       head.clusters == 0 or
       descriptor.count != #sizeof(CookedClusterHead) + groupBytes + clusterBytes
    {
        return {}
    }

    let groups   = Swag.makeSlice(cast([*] const CookedClusterGroup, descriptor.buffer + #sizeof(CookedClusterHead)), head.groups)
    let clusters = Swag.makeSlice(cast([*] const CookedCluster, descriptor.buffer + #sizeof(CookedClusterHead) + groupBytes), head.clusters)

    // Groups list their children in order, each in its own page of the same parts.
    var result:   #returntype
    var products: Array!{u32}
    products.resize(head.groups)
    var indices = 0_u64
    for record, number in groups
    {
        let page = pack.find(MeshPageCook.pageName(number))
        if record.firstChild != result.clusters.count or
           record.childCount == 0 or
           record.childCount > head.clusters - record.firstChild or
           record.reserved != 0 or
           not Math.isFinite(record.radius) or
           not Math.isFinite(record.error) or
           record.radius < 0 or
           record.error < 0 or
           not Math.isFinite(record.center.x) or
           not Math.isFinite(record.center.y) or
           not Math.isFinite(record.center.z) or
           page == Streaming.Pack.NoResource or
           pack.resourceKind(page) != cast(u32, CookedSection.MeshClusters) or
           pack.partCount(page) != record.childCount
        {
            return {}
        }

        var group = MeshClusterGroup{center: record.center, radius: record.radius, error: record.error,
                                     firstChild: record.firstChild, childCount: record.childCount,
                                     resource: page, bytes: pack.resourceSize(page)}
        for index in record.childCount
        {
            let cluster = clusters[record.firstChild + index]
            let part    = pack.part(page, index)
            if part.size != cluster.bytes or
               part.size < #sizeof(StreamedGeometry) or
               cluster.reserved != 0 or
               cluster.indexCount == 0 or
               cluster.indexCount % 3 or
               cluster.indexCount > MeshPageCook.ClusterTriangles * 3 or
               cluster.bounds.isEmpty() or
               not Math.isFinite(cluster.bounds.radius())
            {
                return {}
            }

            // What the cluster stands for lies within its parent, and is not coarser than it.
            var center = cluster.bounds.center()
            var radius = cluster.bounds.radius()
            if cluster.source == MeshPageCook.NoGroup
            {
                indices += cluster.indexCount
            }
            else
            {
                if cluster.source >= number or groups[cluster.source].error > record.error
                {
                    return {}
                }

                center = groups[cluster.source].center
                radius = groups[cluster.source].radius
                products[cluster.source] += 1
            }

            if (center - record.center).length() + radius > record.radius
            {
                return {}
            }

            result.clusters.add({bounds: cluster.bounds, source: cluster.source, group: cast(u32, number), indexCount: cluster.indexCount, part: part})
            group.bounds.add(cluster.bounds)
        }

        result.groups.add(group)
    }

    // Every group but the root produced clusters; the root produced none.
    for count, number in products where (count == 0) != (number + 1 == products.count)
    {
        return {}
    }

    if result.clusters.count != head.clusters or indices != indexCount
    {
        return {}
    }

    // The parents of each group, once each. Clusters follow their parent in order, so the
    // parents of one producing group arrive sorted.
    var last: Array!{u32}
    last.resize(head.groups)
    for ref value in last
    {
        deref value = MeshPageCook.NoGroup
    }

    for cluster in result.clusters where cluster.source != MeshPageCook.NoGroup and last[cluster.source] != cluster.group
    {
        last[cluster.source] = cluster.group
        result.groups[cluster.source].parentCount += 1
    }

    var first = 0_u32
    for ref group in result.groups
    {
        group.firstParent = first
        first += group.parentCount
        group.parentCount = 0
    }

    result.parents.resize(first)
    for ref value in last
    {
        deref value = MeshPageCook.NoGroup
    }

    for cluster in result.clusters where cluster.source != MeshPageCook.NoGroup and last[cluster.source] != cluster.group
    {
        last[cluster.source] = cluster.group
        let group = ref result.groups[cluster.source]
        result.parents[group.firstParent + group.parentCount] = cluster.group
        group.parentCount += 1
    }

    return result
}

private impl Renderer
{
    mtd addMeshPageDraw(item: DrawItem, level: u32 = NoLevel)
    {
        .meshPageDraws.add(item)
        .meshPageDrawLevels.add(level)
    }

    // Cuts the hierarchy of streamed primitive `meshIndex`, drawn by `item`, as `view` asks,
    // resident or not, into `.meshClusterRefine` and `.meshClusterDraws`. False when the primitive
    // has no hierarchy to cut, or when the cut saves too few triangles over the classic level
    // within the same error, where a local unit covers `scale` pixels, to justify several draws.
    mtd wantedMeshClusters(item: DrawItem, meshIndex: u32, view: MeshClusterView, scale: f32)->bool
    {
        let streamed = ref (unwrap .meshStreaming).meshes[meshIndex]
        if streamed.clusters.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           streamed.priority <= 0 or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        var classic = streamed.levels.count - 1
        while classic and (view.error == 0 or streamed.levels[classic].error * scale > view.error)
        {
            classic -= 1
        }

        let dag           = ref streamed.clusters
        let indexLimit    = cast(u64, streamed.levels[classic].indexCount) * 2 / 3
        let fallbackBytes = streamed.levels.back().bytes
        if dag.groups[dag.root()].bytes + fallbackBytes > .meshMemoryBudget
        {
            return false
        }

        dag.cut(ref .meshClusterRefine, view)
        .meshClusterDraws.clear()
        return dag.drawn(.meshClusterRefine.toSlice(), view.frustum, ref .meshClusterDraws) <= indexLimit
    }

    // Cuts the hierarchy of streamed primitive `meshIndex` as `view` asks, refining only the groups
    // whose page is resident, and leaves the clusters it draws in `.meshClusterDraws`. False when
    // the root page is missing: the classic mesh covers the wait.
    mtd residentMeshClusters(meshIndex: u32, view: MeshClusterView)->bool
    {
        let dag = ref (unwrap .meshStreaming).meshes[meshIndex].clusters
        var cut = view
        cut.resident = true
        dag.cut(ref .meshClusterRefine, cut)
        if .meshClusterRefine[dag.root()] == 0
        {
            return false
        }

        .meshClusterDraws.clear()
        discard dag.drawn(.meshClusterRefine.toSlice(), view.frustum, ref .meshClusterDraws)
        return true
    }

    // Plans the camera's draws of a dense primitive by a cut of its cluster hierarchy. When the
    // cut the screen asks for saves enough triangles over the classic level, ask for the pages it
    // refines, or, with `draw`, draw the cut the resident pages allow: a group whose page is
    // missing shows through its resident ancestors.
    mtd measureMeshClusters(world: *const RenderWorld, item: DrawItem, viewProjection: Matrix4x4, meshIndex: u32, scale: f32, eye: Vector3, pixels: f32, draw: bool = false)->bool
    {
        let streaming = unwrap .meshStreaming
        let transform = world.transforms[item.instance]
        let view      = MeshClusterView{frustum: Frustum3.fromMatrix(transform.multiplied(viewProjection)),
                                        transform: transform,
                                        eye: eye,
                                        pixels: pixels,
                                        scale: largestScale(transform),
                                        error: streaming.levelError}
        if not .wantedMeshClusters(item, meshIndex, view, scale)
        {
            return false
        }

        if draw
        {
            if not .residentMeshClusters(meshIndex, view)
            {
                return false
            }

            let dag = ref streaming.meshes[meshIndex].clusters
            for cluster in .meshClusterDraws
            {
                .addMeshPageDraw(item, dag.clusters[cluster].slot)
            }

            return true
        }

        // Ancestors are listed first: on a tie of priorities, they are planned first.
        let streamed = ref streaming.meshes[meshIndex]
        let dag      = ref streamed.clusters
        let root     = dag.root()
        for index in dag.groups.count
        {
            let number = root - cast(u32, index)
            if .meshClusterRefine[number] == 0
            {
                continue
            }

            let group = ref dag.groups[number]
            if not group.wanted
            {
                streaming.pageDemand.add({meshIndex, number})
                group.wanted = true
            }

            let priority = Math.min(.meshClusterRefine[number], MeshClusterDag.RootPriority) * streamed.priority
            group.priority = Math.max(priority, group.priority)
        }

        return true
    }

    // Plans the casters of a dense primitive drawn by `item` in shadow view `view` by a cut of its
    // cluster hierarchy, measured in texels of the view with the error of
    // [[Prism.Renderer.setMeshShadowLevelError]], and leaves the clusters the resident pages allow
    // in `.meshClusterDraws`. The pages the cut refines stream with the camera's from the next
    // plan. False when the primitive has no hierarchy to cut, when the classic level within the
    // same error is cheaper, or when the root page is missing: the caster draws a classic level.
    mtd shadowMeshClusters(world: *const RenderWorld, view: *const ShadowView, item: DrawItem)->bool
    {
        let streaming = .meshStreaming
        if not streaming or not streaming.hasClusters or item.primitive >= streaming.byPrimitive.count
        {
            return false
        }

        let meshIndex = streaming.byPrimitive[item.primitive]
        if meshIndex == MeshStreaming.NotStreamed or world.isDeformed(item.instance)
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let texels    = shadowTexels(view)
        let cut       = MeshClusterView{frustum: Frustum3.fromMatrix(transform.multiplied(view.viewProjection)),
                                        transform: transform,
                                        depth: texels.depth,
                                        shadow: true,
                                        pixels: texels.pixels,
                                        scale: largestScale(transform),
                                        error: .meshShadowError}
        if not .wantedMeshClusters(item, meshIndex, cut, .shadowMeasure(world, view, item.instance, item.primitive).texels)
        {
            return false
        }

        // Ancestors first, as the camera lists them.
        let streamed = ref streaming.meshes[meshIndex]
        let root     = streamed.clusters.root()
        for index in .meshClusterRefine.count
        {
            let number = root - cast(u32, index)
            let value  = .meshClusterRefine[number]
            if value > 0
            {
                streaming.shadowPages.add({meshIndex, number, Math.min(value, MeshClusterDag.RootPriority) * streamed.priority})
            }
        }

        return .residentMeshClusters(meshIndex, cut)
    }

    // Replaces the camera's draws of dense primitives by the clusters of a cut of their hierarchy.
    // With `gpuClusters`, the draws whose cut the GPU can draw go to the GPU's cut
    // ([[GpuClusterCut]]) instead.
    mtd expandClusterDraws(world: *const RenderWorld, viewProjection: Matrix4x4, gpuClusters: bool = false)
    {
        .meshPageDrawLevels.clear()
        .gpuCulling.clusterViews.clear()
        .gpuCulling.clusterItems.clear()
        if not .meshStreaming or not .meshStreaming.hasClusters
        {
            return
        }

        let onGpu = gpuClusters and (catch .refreshClusterResidency() orelse false)

        let streaming = .meshStreaming
        .meshPageDraws.clear()
        for item in .drawItems
        {
            if item.primitive < streaming.byPrimitive.count
            {
                let index = streaming.byPrimitive[item.primitive]
                if index != MeshStreaming.NotStreamed
                {
                    let view = .screenMeasure(world, item.instance, item.primitive, .lodEye, .lodPixels, 1)

                    // The GPU cuts for the undeformed instances; the others draw their cut here.
                    if view.seen and onGpu and not world.isDeformed(item.instance)
                    {
                        if not .queueClusterCut(world, deref item, viewProjection, index, view.scale)
                        {
                            .addMeshPageDraw(deref item)
                        }

                        continue
                    }

                    if view.seen and .measureMeshClusters(world, deref item, viewProjection, index, view.scale, .lodEye, .lodPixels, draw: true)
                    {
                        continue
                    }
                }
            }

            .addMeshPageDraw(deref item)
        }

        var original = #move .drawItems
        .drawItems     = #move .meshPageDraws
        .meshPageDraws = #move original
    }

    // Gives the pages the views refine the space left by the existing mesh plan, most needed
    // first. A page is kept only below kept parents, so ancestors load before descendants.
    // Pages no view refines are released.
    mtd pumpMeshPages(streaming: *MeshStreaming, room: u64, spent: *u64) fail
    {
        for load in streaming.previousPages
        {
            let dag = ref streaming.meshes[load.mesh].clusters
            if not dag.groups[load.group].wanted
            {
                .dropMeshGroup(streaming, dag, load.group)
            }
        }

        var resident = 0_u64
        .meshPageKeys.clear()
        for ref load, number in streaming.pageDemand
        {
            let mesh  = ref streaming.meshes[load.mesh]
            let group = ref mesh.clusters.groups[load.group]
            load.load     = false
            group.planned = false
            if not mesh.pack or mesh.clustersFailed or mesh.priority <= 0
            {
                .dropMeshGroup(streaming, ref mesh.clusters, load.group)
                continue
            }

            if group.resident
            {
                resident += group.bytes
            }

            .meshPageKeys.add((cast(u64, ~orderedBits(group.priority)) << 32) | number)
        }

        let classic   = .meshResidentBytes() - resident
        var remaining = classic < .meshMemoryBudget ? Math.min(room, .meshMemoryBudget - classic) : 0
        Slice.sort(.meshPageKeys.toSlice())
        for key in .meshPageKeys
        {
            let load  = ref streaming.pageDemand[key & 0xFFFF_FFFF]
            let dag   = ref streaming.meshes[load.mesh].clusters
            let group = ref dag.groups[load.group]
            var ready = group.bytes <= remaining
            for parent in dag.parentsOf(load.group) where not dag.groups[parent].planned
            {
                ready = false
            }

            if not ready
            {
                .dropMeshGroup(streaming, dag, load.group)
                continue
            }

            remaining     -= group.bytes
            load.load     = true
            group.planned = true
        }

        for key in .meshPageKeys
        {
            let load = streaming.pageDemand[key & 0xFFFF_FFFF]
            let mesh = ref streaming.meshes[load.mesh]
            if load.load and not mesh.clustersFailed
            {
                try .pumpMeshGroup(streaming, mesh, load.group, spent)
            }
        }
    }

    mtd dropMeshGroup(streaming: *MeshStreaming, dag: *MeshClusterDag, number: u32)
    {
        let group = ref dag.groups[number]
        group.planned = false
        if group.request.isValid()
        {
            streaming.loader.release(group.request)
            group.request = {}
        }

        .releaseMeshGroup(streaming, dag, number)
    }

    mtd releaseMeshGroup(streaming: *MeshStreaming, dag: *MeshClusterDag, number: u32)
    {
        let group = ref dag.groups[number]
        if not group.resident
        {
            return
        }

        for index in group.firstChild until group.firstChild + group.childCount
        {
            .releaseLevel(ref .meshLevels[dag.clusters[index].slot])
        }

        if group.place.chunk != ClusterPagePool.NoChunk
        {
            .meshLevelBytes -= group.place.bytes
            .clusterPages.release(.device, group.place)
            group.place = {}
        }

        group.resident = false
        streaming.residentRegions -= group.childCount
        .clusterResidencyDirty = true
    }

    // Reads the page of a group, then writes its children to the GPU at once, so that siblings
    // are resident together: one set of buffers holds them all, each child a range of indices
    // after the one before, so that siblings drawn together draw in one call.
    mtd pumpMeshGroup(streaming: *MeshStreaming, mesh: *StreamedMesh, number: u32, spent: *u64) fail
    {
        let dag   = ref mesh.clusters
        let group = ref dag.groups[number]
        if group.resident
        {
            return
        }

        if not group.request.isValid()
        {
            let pack   = unwrap mesh.pack
            let index  = pack.packIndex()
            let chunks = index.resourceChunks(group.resource)
            let start  = index.chunk(chunks.first)

            let identity: [2] u64 = [index.key, start.fileOffset]
            let key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref identity), #sizeof(identity)), 0xA29B_0418_5EAE_9815)
            group.request = streaming.loader.request({source: pack,
                                                      resource: index.resourceName(group.resource),
                                                      offset: 0,
                                                      size: group.bytes,
                                                      priority: MeshStreaming.CoarsePriority + Math.log2(Math.max(group.priority, 1)),
                                                      key: key})
            return
        }

        switch streaming.loader.state(group.request)
        {
        case .Failed:
            mesh.clustersFailed = true
            .dropMeshGroup(streaming, dag, number)

        case .Ready:
            if deref spent and deref spent + group.bytes > .meshUploadBudget
            {
                return
            }

            // Check every child before writing any.
            let data   = streaming.loader.data(group.request)
            var layout = GeometryView{}
            var valid  = true
            for index in group.firstChild until group.firstChild + group.childCount
            {
                let cluster  = ref dag.clusters[index]
                let geometry = catch geometryOf(data[cluster.part.offset until cluster.part.offset + cluster.part.size])
                {
                    mesh.clustersFailed = true
                    .dropMeshGroup(streaming, dag, number)
                    return
                }

                let head = geometry.head
                if index == group.firstChild
                {
                    layout = geometry.view
                }

                valid = valid and
                        head.indexCount == cluster.indexCount and
                        head.vertexCount <= MeshPageCook.ClusterTriangles * 3 and
                        head.extraSets <= 3 and
                        head.extraCount == head.vertexCount * (head.extraSets * 2 + (head.hasColors ? 4 : 0)) and
                        geometry.view.extraSets == layout.extraSets and
                        geometry.view.hasColors == layout.hasColors and
                        geometry.view.flatNormals == layout.flatNormals
                for vertex in geometry.view.indices where vertex >= geometry.view.vertices.count
                {
                    valid = false
                }
            }

            if not valid
            {
                mesh.clustersFailed = true
                .dropMeshGroup(streaming, dag, number)
                return
            }

            // The children one after the other, their indices moved past the vertices before them.
            var vertices: Array!{Vertex}
            var extras:   Array!{f32}
            var indices:  Array!{u32}
            for index in group.firstChild until group.firstChild + group.childCount
            {
                let cluster  = ref dag.clusters[index]
                let geometry = try geometryOf(data[cluster.part.offset until cluster.part.offset + cluster.part.size])
                let base     = cast(u32, vertices.count)
                vertices.add(geometry.view.vertices)
                extras.add(geometry.view.extras)
                for vertex in geometry.view.indices
                {
                    indices.add(base + vertex)
                }
            }

            layout.vertices = vertices.toSlice()
            layout.extras   = extras.toSlice()
            layout.indices  = indices.toSlice()

            // With GPU culling, the page goes to the pool, whose chunks the GPU's cut draws from.
            var buffers = GpuMeshLevel{}
            var first   = 0_u32
            if .poolsClusterPages()
            {
                let extraStride = layout.extras.count ? cast(u32, (layout.extraSets * 2 + (layout.hasColors ? 4 : 0)) * #sizeof(f32)) : 0
                group.place = try .clusterPages.place(.device, layout, extraStride)
                let chunk = ref .clusterPages.chunks[group.place.chunk]
                buffers         = {vertices: chunk.vertices, extras: chunk.extras, indices: chunk.indices}
                first           = group.place.indices.first
                .meshLevelBytes += group.place.bytes
            }
            else
            {
                let created = try .createGeometry(layout)
                buffers = {vertices: created.vertices, extras: created.extras, indices: created.indices, bytes: created.bytes}
            }

            for index in group.firstChild until group.firstChild + group.childCount
            {
                let cluster = ref dag.clusters[index]
                if cluster.slot == NoLevel
                {
                    cluster.slot = cast(u32, .meshLevels.count)
                    .meshLevels.add(GpuMeshLevel{})
                }

                let error = cluster.source == MeshPageCook.NoGroup ? 0 : dag.groups[cluster.source].error
                .meshLevels[cluster.slot] = {vertices: buffers.vertices, extras: buffers.extras, indices: buffers.indices,
                                             indexCount: cluster.indexCount, firstIndex: first, error: error,
                                             bytes: index == group.firstChild ? buffers.bytes : 0, drawBounds: WorldBox.from(cluster.bounds)}
                first += cluster.indexCount
            }

            .meshLevelBytes += buffers.bytes
            deref spent     += group.bytes
            streaming.bytes += group.bytes
            group.resident  = true
            streaming.residentRegions += group.childCount
            .clusterResidencyDirty = true
            streaming.loader.release(group.request)
            group.request = {}

        default:
            break
        }
    }
}
