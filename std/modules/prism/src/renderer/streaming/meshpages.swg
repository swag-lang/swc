#global internal

using Core, Core.Math, Core.Math.Geometry

// A cluster of the hierarchy of a dense primitive, as its pack lists it. Each cluster streams on
// its own: a view reads only the clusters it draws, and those that stand in for them while they
// load (std.prism.012).
struct MeshCluster
{
    uploadSequence: u64
    bounds:         Bounds
    cone:           Vector4     // Normal cone of its triangles ([[CookedCluster.cone]]).
    source:         u32         // Group that produced it; `MeshPageCook.NoGroup` for the original surface.
    group:          u32         // Group it is a child of.
    indexCount:     u32
    resource:       u32      // Its geometry in the pack.
    bytes:          u64      // Bytes of that resource.
    slot:           u32 = NoLevel     // Entry in Renderer.meshLevels.
    resident:       bool     // Whether its geometry is on the GPU.
    priority:       f32
    needed:         u32     // Plan of the last batch whose views needed it ([[MeshStreaming.plans]]).
    requested:      f32     // Priority last assigned to the cluster's read handle.
    liveIndex:      u32     // One-based position in [[MeshStreaming.liveClusters]], or zero.
    wantedBatch:    u64     // Demand batch plus one, including pages kept for retention.
    demandIndex:    u32     // Position in this batch's demand.
    captureSerial:  u32     // Capture that counted this page's resources.
    captureIndex:   u32     // Position in the capture's entries.
    uploadReady:    bool    // The resource stores the final 16-bit-index page in one raw chunk.
    mapped:         maybe *MappedUpload
    request:        Streaming.Request
    place:          ClusterPagePlace     // Where its geometry lies in the page pool, while resident.
}

impl MeshCluster
{
    // A prior demand can need retirement only while it holds a read, transfer or resident page.
    mtd const holdsResources()->bool => .resident or .request.isValid() or .uploadSequence != 0

    mtd const isWanted(plans: u32)->bool => .wantedBatch == cast(u64, plans) + 1

    mtd const readPriority()->f32 => MeshStreaming.CoarsePriority + Math.log2(Math.max(.priority, 1))

    // Returns the bytes its page takes in the pool: those it holds there, or at most those it will.
    mtd const poolBytes()->u64
    {
        if .resident or .uploadSequence
        {
            return .place.bytes
        }

        return .bytes + (.uploadReady ? 0 : ClusterPage.widenedBytes(.indexCount))
    }
}

// A group of the hierarchy: the clusters it merged are its children.
struct MeshClusterGroup
{
    center:      Vector3     // Sphere enclosing those of the groups below it, for a cut deciding each group alone.
    radius:      f32
    bounds:      Bounds     // Box of its children, where the clusters it produced lie.
    reach:       Bounds     // Box of its children and of every group below it ([[CookedClusterGroup.reach]]).
    error:       f32        // Error of the clusters it produced, in the primitive's local units.
    spacing:     f32 = Swag.F32.Max     // Most distance between local samples after refining this group.
    firstChild:  u32
    childCount:  u32
    firstParent: u32     // Groups its products are children of, in `MeshClusterDag.parents`.
    parentCount: u32
    bytes:       u64     // Bytes of the resources of its children.
    poolBytes:   u64     // Bytes their pages take at most in the page pool.
}

// Classic fallback can span the whole primitive. Only the cluster
// traversal clips its distance bound to the visible portion of a group.
internal func cameraLodDepth(projection: Matrix4x4)->Vector4
{
    return {projection.m[0, 3], projection.m[1, 3], projection.m[2, 3], 0}
}

internal func clusterLodDepth(projection: Matrix4x4)->Vector4
{
    let m       = projection.m
    let forward = Vector3{m[0, 3], m[1, 3], m[2, 3]}
    if forward.dot(forward) == 0
    {
        return {}
    }

    // Only the visible part of a wide box contributes. Bound its angle
    // by the most oblique frustum corner, including an off-center lens.
    let x  = Vector3{m[0, 0], m[1, 0], m[2, 0]}
    let y  = Vector3{m[0, 1], m[1, 1], m[2, 1]}
    let dx = x.dot(forward)
    let dy = y.dot(forward)
    let u  = (1 + Math.abs(dx)) / Math.max((x - forward * dx).length(), 0.000001)
    let v  = (1 + Math.abs(dy)) / Math.max((y - forward * dy).length(), 0.000001)
    return {forward.x, forward.y, forward.z, 1 / Math.sqrt(1 + u * u + v * v)}
}

// Matches the perspective bound in visibility/shaders/lod.swg.
internal func lodDistance(offset, extent: Vector3, depth: Vector4)->f32
{
    let forward = Vector3{depth.x, depth.y, depth.z}
    if forward.dot(forward) == 0
    {
        return 1
    }

    let along = Vector3{Math.abs(depth.x), Math.abs(depth.y), Math.abs(depth.z)}
    let delta = Vector3{Math.abs(offset.x), Math.abs(offset.y), Math.abs(offset.z)}
    let gap   = delta - extent
    let near  = Vector3{Math.max(gap.x, 0), Math.max(gap.y, 0), Math.max(gap.z, 0)}
    let z     = Math.max(forward.dot(offset) - along.dot(extent), near.length() * depth.w)
    return z * Math.max(depth.w, z / Math.max((delta + extent).length(), 0.0001))
}

// How one view measures the hierarchy of one instance.
struct MeshClusterView
{
    frustum:   Frustum3     // In the primitive's local space.
    transform: Matrix4x4
    eye:       Vector3     // Point a camera measures distances from.
    depth:     Vector4     // Camera forward and minimum view cosine, or the shadow clip-W column.
    shadow:    bool        // Whether distances are measured along `depth` rather than from `eye`.
    pixels:    f32         // Pixels or texels a unit at a distance of one covers.
    scale:     f32         // Largest scale of `transform`.
    error:     f32         // Pixels the error of a drawn cluster may cover; zero for the finest.
    adaptive:  bool        // Limit refinement by projected triangle density.
    resident:  bool        // Whether the cut refines only as far as the resident clusters allow.
}

// Includes the positions produced by applying the model transform before the
// projection, as the raster vertex stages do. A composed plane can cancel a
// large translation that rounded away part of a vertex's local position.
func clusterFrustum(model, projection: Matrix4x4, bounds: Bounds, windReach: f32, padInShader = false)->Frustum3
{
    let padding   = padInShader ? 0.0_f32 : windReach
    let magnitude = Vector3.max(bounds.min.absolute(), bounds.max.absolute()) + Vector3{windReach, windReach, windReach}
    let local: [4] f32 = [magnitude.x, magnitude.y, magnitude.z, 1]
    var world, clip: [4] f32
    for axis in 4
    {
        for row in 4
        {
            world[axis] += Math.abs(model.m[row, axis]) * local[row]
        }
    }

    for axis in 4
    {
        for row in 4
        {
            clip[axis] += Math.abs(projection.m[row, axis]) * world[row]
        }
    }

    // Both evaluation orders use products and sums of these terms. Allow
    // for their rounding before normalizing the plane's distance.
    let matrix = model.multiplied(projection)
    var result = Frustum3.fromMatrix(matrix)
    let planes = [ref result.left, ref result.right, ref result.bottom, ref result.top, ref result.near, ref result.far]
    for plane, index in planes
    {
        let axis = index / 2
        let side = index & 1 ? -1.0_f32 : 1.0_f32
        let norm = Vector3{matrix.m[0, 3] + side * matrix.m[0, axis],
                           matrix.m[1, 3] + side * matrix.m[1, axis],
                           matrix.m[2, 3] + side * matrix.m[2, axis]}
        let length = norm.length()
        if length > 0
        {
            let normal = plane.normal.absolute()
            plane.distance -= (clip[3] + clip[axis]) * Shading.CutView.ClipRoundoff / length + (normal.x + normal.y + normal.z) * padding
        }
    }

    return result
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

        return lodDistance((box.min + box.max) * 0.5 - .eye, (box.max - box.min) * 0.5, .depth)
    }
}

// The cluster hierarchy of a dense primitive: groups finest first, the root last.
//
// A cut draws each cluster whose parent group is refined and whose producing group is not. A group
// is refined when the error of what it produced covers more than the view allows where its
// children lie, or when a group below it is refined. The refined groups are thus closed toward the
// root: the products of a group never show beside its children, and any such set is a watertight
// cut. Each group is measured on its own children, not on the sphere enclosing those below it,
// which grows faster than the surface a group covers and would refine coarse groups far from what
// the view needs.
//
// Clusters are resident one by one. When residency is asked, a group stays refined only while
// every group its products belong to does, and each of its children inside the view is resident
// or replaced by the refined group that produced it: a missing cluster shows through its resident
// ancestors, and children out of view or refined further need not be resident at all. The cut is
// then the largest closed set of wanted groups that holds this, which removing the groups that
// fail it until none does reaches whatever their order; the GPU's cut ([[GpuClusterCut]]) finds
// the same set.
struct MeshClusterDag
{
    groups:    Array!{MeshClusterGroup}
    clusters:  Array!{MeshCluster}
    parents:   Array!{u32}
    aggregate: bool    // The cook measured projected spacing on disconnected surfaces.
    residency: u64     // Arrival stamp for cached depth. Releasing storage does not change the surface.
}

// Demand of a shadow view for a cluster.
struct MeshClusterDemand
{
    mesh:     u32
    cluster:  u32
    priority: f32
}

// A cluster the views of a batch ask for.
struct MeshClusterLoad
{
    mesh:        u32
    cluster:     u32
    matchesPlan: bool     // Whether this row is already counted as matching the finished plan.
    priority:    f32      // Priority in the sampled cut, carried when the capture spans frames.
}

impl MeshClusterDag
{
    // Highest priority of a cluster, that of the children of the root, which every cut needs.
    const RootPriority = Shading.RootPriority

    mtd const isEmpty()->bool => .groups.isEmpty()

    mtd const root()->u32 => cast(u32, .groups.count - 1)

    // Whether a pack describing `other` holds the pages of this hierarchy, each under the same resource.
    mtd const isSame(other: *const MeshClusterDag)->bool
    {
        if .groups.count != other.groups.count or .clusters.count != other.clusters.count
        {
            return false
        }

        for ref cluster, number in .clusters
        {
            let same = ref other.clusters[number]
            if cluster.source != same.source or
               cluster.group != same.group or
               cluster.indexCount != same.indexCount or
               cluster.resource != same.resource or
               cluster.bytes != same.bytes or
               cluster.uploadReady != same.uploadReady
            {
                return false
            }
        }

        return true
    }

    mtd const parentsOf(group: u32)->[..] const u32
    {
        let entry = .groups[group]
        return .parents.toSlice()[entry.firstParent until entry.firstParent + entry.parentCount]
    }

    // Returns the children of group `group`, by their numbers from `firstChild` on.
    mtd const childrenOf(group: u32)->[..] const MeshCluster
    {
        let entry = .groups[group]
        return .clusters.toSlice()[entry.firstChild until entry.firstChild + entry.childCount]
    }

    // Reports whether every child of group `group` is resident.
    mtd const isGroupResident(group: u32)->bool
    {
        for cluster in .childrenOf(group) where not cluster.resident
        {
            return false
        }

        return true
    }

    // Bounds the distance between the samples of the surface once each group is refined, from the
    // box and the triangles of each of its children. A surface that closes around its box, as a
    // cube of `n` triangles does, has a grid whose edge is twice the diagonal over the root of `n`.
    // The diagonal of a long or curved patch counts whole, and the sparsest child decides, so that
    // dense details never hide the facets of a plain part beside them. A group of an aggregate
    // keeps the spacing its cook measured.
    mtd measureSpacing()
    {
        for ref group, number in .groups where number != .root() and group.spacing == Swag.F32.Max
        {
            var spacing: f32
            for cluster in .childrenOf(cast(u32, number))
            {
                let triangles = cast(f32, cluster.indexCount / 3)
                let size  = cluster.bounds.size()
                let faces = size.x * size.y + size.y * size.z + size.z * size.x
                spacing = Math.max(spacing, Math.max(size.length(), Math.sqrt(2 * faces)) / Math.sqrt(triangles))
            }

            group.spacing = spacing
        }
    }

    // Returns the screen pixels the error of what `group` produced covers at the point of its
    // children nearest to the eye, or zero when its children are out of view.
    mtd const projectedError(group: MeshClusterGroup, view: MeshClusterView)->f32
    {
        if not view.frustum.intersects({min: group.bounds.min, max: group.bounds.max})
        {
            return 0
        }

        // Zero tolerance requests all visible source detail, including
        // changes to attributes on coplanar faces with no position error.
        if view.error == 0
        {
            return 1
        }

        let nearest = view.nearest(group.bounds.transformed(view.transform))
        let error = view.adaptive and (not view.shadow or .aggregate) ? Math.min(group.error, group.spacing) : group.error
        return error * view.pixels * view.scale / Math.max(nearest, 0.0001)
    }

    // Returns an error, in the primitive's local units, that the cut of `view` refines nowhere:
    // it stays below the view's own where the whole hierarchy comes nearest. Most groups of a
    // distant instance are finer, and one comparison settles them.
    mtd const settledError(view: MeshClusterView)->f32
    {
        let reach  = .groups[.root()].reach
        let pixels = view.pixels * view.scale
        if view.error == 0 or reach.isEmpty() or pixels <= 0
        {
            return -1
        }

        // The margin covers the rounding of the distance and of the projection.
        const Margin = 0.999_f32
        return Margin * view.error * Math.max(view.nearest(reach.transformed(view.transform)), 0.0001) / pixels
    }

    // Fills `refine` with, for each group, the screen pixels whose error makes the cut refine it,
    // the largest of its own and of the groups below it, and zero when the cut does not refine it.
    mtd const cut(refine: *Array!{f32}, view: MeshClusterView)
        where ends refine
    {
        refine.resize(.groups.count)
        for ref value in deref refine
        {
            deref value = 0
        }

        // What each group asks, finest first, raises every group its products belong to.
        let root    = .root()
        let settled = .settledError(view)
        for ref group, number in .groups
        {
            var value = refine[number]
            if number == root
            {
                value = RootPriority
            }
            else if group.error > settled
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

        if view.resident
        {
            .keepResident(refine, view.frustum)
        }
    }

    // Leaves refined in `refine`, a cut closed toward the root, the groups the resident clusters
    // allow inside `frustum`, as the hierarchy describes; the others become zero.
    mtd const keepResident(refine: *Array!{f32}, frustum: Frustum3)
    {
        // Removing a group can make its parents and the groups below it fail, so passes repeat
        // until one removes none. Parents come first, so that a removal reaches below at once.
        let root    = .root()
        let refined = refine.toSlice()
        var removed = true
        while removed
        {
            removed = false
            for index in .groups.count
            {
                let number = root - cast(u32, index)
                if refine[number] != 0 and not .keepsRefined(refined, number, frustum)
                {
                    refine[number] = 0
                    removed        = true
                }
            }
        }
    }

    // Reports whether the refined group `group` can stay refined in the cut `refine`: whether the
    // groups its products belong to are, and each child of it inside `frustum` is resident or
    // replaced by its refined producer.
    mtd const keepsRefined(refine: [..] const f32, group: u32, frustum: Frustum3)->bool
    {
        for parent in .parentsOf(group) where refine[parent] == 0
        {
            return false
        }

        for cluster in .childrenOf(group) where not cluster.resident
        {
            if cluster.source != MeshPageCook.NoGroup and refine[cluster.source] != 0
            {
                continue
            }

            if frustum.intersects({min: cluster.bounds.min, max: cluster.bounds.max})
            {
                return false
            }
        }

        return true
    }

    // Adds to `output` the clusters a cut draws inside `frustum`, and returns their indices.
    mtd const drawn(refine: [..] const f32, frustum: Frustum3, output: *Array!{u32})->u64
        where ends output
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

    // Keep intermediate products so a camera that steps back can draw its
    // new cut immediately. The planner still admits ancestors before detail.
    mtd const demandCamera(wanted: [..] const f32, output: *Array!{u32})
        where ends output
    {
        for index in .groups.count
        {
            let number = .root() - cast(u32, index)
            if wanted[number] > 0
            {
                let group = .groups[number]
                for child in group.firstChild until group.firstChild + group.childCount
                {
                    output.add(child)
                }
            }
        }
    }

    // Adds to `output` the clusters that a shadow whose wanted cut is `wanted` and whose resident cut
    // is `resident` needs, the children of the root first and those of each group before those of
    // the groups below it: every child of the root, so that the view, or the next one anywhere on
    // the primitive, always has a cut to draw; then the clusters the wanted cut draws; those the
    // resident cut draws, which stand in for them while they load; and every child of each group
    // the wanted cut refines and the resident one does not yet, at every depth at once, so that
    // the levels a region newly in view needs load together rather than one per round trip. Their
    // value, the largest of the groups below, reads the coarser ones first. Once the wanted
    // clusters are resident, the two cuts agree and the view needs only what it draws and the
    // root: children refined further are never read.
    //
    // A group the cut refines needs all of its children, in view or not. The resident cut keeps a
    // group refined only while each of its children in view is resident, so one child that the
    // moving view reaches before it loads would send the whole region below that group back to
    // its coarser products. The cut refines only groups in view, so the children out of view form
    // one ring around it.
    mtd const demand(wanted, resident: [..] const f32, output: *Array!{u32})
        where ends output
    {
        let root = .root()
        for index in .groups.count
        {
            let number = root - cast(u32, index)
            if wanted[number] == 0
            {
                continue
            }

            let next  = resident[number] == 0
            let group = .groups[number]
            for child in group.firstChild until group.firstChild + group.childCount
            {
                let cluster       = ref .clusters[child]
                let source        = cluster.source
                let drawsWanted   = source == MeshPageCook.NoGroup or wanted[source] == 0
                let drawsResident = resident[number] != 0 and (source == MeshPageCook.NoGroup or resident[source] == 0)
                if number == root or next or drawsWanted or drawsResident
                {
                    output.add(cast(u32, child))
                }
            }
        }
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
       head.flags & ~MeshPageCook.UploadReadyPages != 0 or
       head.groups == 0 or
       head.clusters == 0 or
       descriptor.count != #sizeof(CookedClusterHead) + groupBytes + clusterBytes
    {
        return {}
    }

    let uploadReady = (head.flags & MeshPageCook.UploadReadyPages) != 0
    let groups   = Swag.makeSlice(cast([*] const CookedClusterGroup, descriptor.buffer + #sizeof(CookedClusterHead)), head.groups)
    let clusters = Swag.makeSlice(cast([*] const CookedCluster, descriptor.buffer + #sizeof(CookedClusterHead) + groupBytes), head.clusters)

    // Groups list their children in order, each child in a resource of its own.
    var result:   #returntype
    var products: Array!{u32}
    result.groups.reserve(head.groups)
    result.clusters.reserve(head.clusters)
    products.resize(head.groups)
    var indices = 0_u64
    for record, number in groups
    {
        if record.firstChild != result.clusters.count or
           record.childCount == 0 or
           record.childCount > head.clusters - record.firstChild or
           record.spacing < 0 or not Math.isFinite(record.spacing) or
           record.reach.isEmpty() or
           not Math.isFinite(record.reach.radius()) or
           not Math.isFinite(record.radius) or
           not Math.isFinite(record.error) or
           record.radius < 0 or
           record.error < 0 or
           not Math.isFinite(record.center.x) or
           not Math.isFinite(record.center.y) or
           not Math.isFinite(record.center.z)
        {
            return {}
        }

        result.aggregate = result.aggregate or record.spacing > 0
        var group = MeshClusterGroup{center: record.center, radius: record.radius, reach: record.reach, error: record.error,
                                     spacing: record.spacing > 0 ? record.spacing : Swag.F32.Max,
                                     firstChild: record.firstChild, childCount: record.childCount}
        for index in record.childCount
        {
            let child    = record.firstChild + index
            let cluster  = clusters[child]
            let resource = pack.find(MeshPageCook.clusterName(child))
            if resource == Streaming.Pack.NoResource or
               pack.resourceKind(resource) != cast(u32, CookedSection.MeshClusters) or
               pack.partCount(resource) != 1 or
               pack.resourceSize(resource) != cluster.bytes or
               cluster.bytes < #sizeof(ClusterPageHead) or
               cluster.bytes > MeshStreaming.MinUploadBytes or
               cluster.reserved != 0 or
               cluster.indexCount == 0 or
               cluster.indexCount % 3 or
               cluster.indexCount > MeshPageCook.ClusterTriangles * 3 or
               cluster.bounds.isEmpty() or
               not Math.isFinite(cluster.bounds.radius()) or
               not MeshPageCook.validCone(cluster.cone)
            {
                return {}
            }

            if uploadReady
            {
                let chunks = pack.resourceChunks(resource)
                if chunks.count != 1 or pack.chunk(chunks.first).codec != .None or cluster.bytes % 4
                {
                    return {}
                }
            }

            // What the cluster stands for lies within its parent, and is not coarser than it.
            var center = cluster.bounds.center()
            var radius = cluster.bounds.radius()
            if not encloses(record.reach, cluster.bounds)
            {
                return {}
            }

            if cluster.source == MeshPageCook.NoGroup
            {
                indices += cluster.indexCount
            }
            else
            {
                if cluster.source >= number or
                   groups[cluster.source].error > record.error or
                   not encloses(record.reach, groups[cluster.source].reach)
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

            let page = MeshCluster{bounds: cluster.bounds, cone: cluster.cone, source: cluster.source, group: cast(u32, number),
                                   indexCount: cluster.indexCount, resource: resource, bytes: cluster.bytes, uploadReady: uploadReady}
            result.clusters.add(page)
            group.bounds.add(cluster.bounds)
            group.bytes     += cluster.bytes
            group.poolBytes += page.poolBytes()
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

    result.measureSpacing()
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

// Reports whether box `outer` contains box `inner`.
private func encloses(outer, inner: Bounds)->bool
{
    return outer.min.x <= inner.min.x and
           outer.min.y <= inner.min.y and
           outer.min.z <= inner.min.z and
           outer.max.x >= inner.max.x and
           outer.max.y >= inner.max.y and
           outer.max.z >= inner.max.z
}

// Requests the resource of `cluster` from `pack` at `priority`. Requests of one cluster, by the
// cut of a view or by a level of detail ([[ClusterLevel]]), share their load while it lives.
func requestMeshCluster(loader: *Streaming.Loader, pack: *Streaming.Pack.Source, cluster: *const MeshCluster, priority: f32, asset: string, mapped: maybe *MappedUpload = null)->Streaming.Request
{
    let index = pack.packIndex()
    let start = index.chunk(index.resourceChunks(cluster.resource).first)
    let identity: [2] u64 = [index.key, start.fileOffset]
    let key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref identity), #sizeof(identity)), 0xA29B_0418_5EAE_9815)
    let desc = Streaming.RequestDesc{source: pack, resource: index.resourceName(cluster.resource),
                                     size: cluster.bytes, priority: priority, key: key,
                                     profileAsset: asset, profileType: .Mesh, verifyBorrowedChunks: true}
    if mapped
    {
        let upload: *MappedUpload = mapped
        return loader.requestIntoOrJoin(desc, upload.bytes[until cluster.bytes], func|upload|()
        {
            discard upload.released.raise()
        })
    }

    return loader.request(desc)
}

private impl Renderer
{
    mtd addMeshPageDraw(item: DrawItem, level: u32 = NoLevel)
    {
        .meshPageDraws.add(item)
        .meshPageDrawLevels.add(level)
    }

    // Cuts the hierarchy of streamed primitive `meshIndex`, drawn by `item`, as `view` asks,
    // resident or not, into `.meshClusterRefine`. A usable hierarchy always wins for the
    // camera. Casters also compare the cut with a classic level at `scale` texels per unit.
    mtd wantedMeshClusters(item: DrawItem, meshIndex: u32, view: MeshClusterView, scale: f32)->bool
    {
        let streamed = ref (unwrap .meshStreaming).meshes[meshIndex]
        if streamed.clusters.isEmpty() or
           not streamed.pack or
           streamed.clustersFailed or
           .materials[.primitives[item.primitive].material].transparent
        {
            return false
        }

        let dag           = ref streamed.clusters
        let fallbackBytes = streamed.levels.back().bytes
        if dag.groups[dag.root()].poolBytes + fallbackBytes > .meshMemoryBudget
        {
            return false
        }

        dag.cut(ref .meshClusterRefine, view)
        .meshClusterDraws.clear()

        // A camera refines the resident cut. Only casters compare its cost
        // with that of a whole level at the same shadow error.
        if not view.shadow or (.gpuCulling.forceResidentClusters and not .primitives[item.primitive].indexCount)
        {
            return true
        }

        var classic = streamed.levels.count - 1
        while classic and (view.error == 0 or streamed.levels[classic].error * scale > view.error)
        {
            classic -= 1
        }

        // A hard virtual-shadow cut can use a finer error for its clusters than for its
        // classic fallback. Match the GPU gate: compare only when the classic level it
        // would actually draw is resident, without streaming it solely for this choice.
        let resident = .primitives[item.primitive].levelResident
        if classic < resident
        {
            var drawable = classic
            while .meshShadowError > view.error and drawable < resident and drawable + 1 < streamed.levels.count and
                  streamed.levels[drawable + 1].error * scale <= .meshShadowError
            {
                drawable += 1
            }
            if drawable < resident
            {
                return true
            }
        }

        let indexLimit = cast(u64, streamed.levels[classic].indexCount) * 2 / 3
        return dag.drawn(.meshClusterRefine.toSlice(), view.frustum, ref .meshClusterDraws) <= indexLimit
    }

    // The root provides coverage before any local refinement can be drawn.
    internal mtd demandClusterRoot(item: DrawItem, meshIndex: u32)->bool
    {
        let streaming = unwrap .meshStreaming
        let streamed  = ref streaming.meshes[meshIndex]
        let dag       = ref streamed.clusters
        let coarsest  = streamed.levels.back()
        if not streamed.pack or
           streamed.clustersFailed or
           .materials[.primitives[item.primitive].material].transparent or
           dag.groups[dag.root()].poolBytes + coarsest.bytes > .meshMemoryBudget
        {
            return false
        }

        let root  = dag.groups[dag.root()]
        let priority = MeshClusterDag.RootPriority * streamed.priority
        for number in root.firstChild until root.firstChild + root.childCount
        {
            streaming.wantCluster(meshIndex, cast(u32, number), priority)
        }

        return true
    }

    // Leaves in `.meshClusterDemand` the clusters of hierarchy `dag` that a view needs inside
    // `frustum` ([[MeshClusterDag.demand]]), its wanted cut being in `.meshClusterRefine`, and its
    // resident cut in `.meshClusterResident`.
    mtd demandMeshClusters(dag: *const MeshClusterDag, frustum: Frustum3)
    {
        let wanted = .meshClusterRefine.toSlice()
        .meshClusterResident.clear()
        .meshClusterResident.add(wanted)
        dag.keepResident(ref .meshClusterResident, frustum)
        .meshClusterDemand.clear()
        dag.demand(wanted, .meshClusterResident.toSlice(), ref .meshClusterDemand)
    }

    // Request the camera cut and its ancestors. When drawing, use the finest
    // resident cut up to the requested detail so missing pages leave no holes.
    mtd measureMeshClusters(world: *const RenderWorld, item: DrawItem, viewProjection: Matrix4x4, meshIndex: u32, scale: f32, eye: Vector3, pixels: f32, draw: bool = false)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
        let streaming = unwrap .meshStreaming
        let streamed = ref streaming.meshes[meshIndex]
        let dag      = ref streamed.clusters
        if dag.isEmpty()
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let view      = MeshClusterView{frustum: clusterFrustum(transform, viewProjection, dag.groups[dag.root()].reach, world.windReach(item.instance) + world.localDisplacement(world.meshes[item.instance], transform) + world.localDisplacement(world.meshes[item.instance], transform)),
                                        transform: transform,
                                        depth: clusterLodDepth(viewProjection),
                                        eye: eye,
                                        pixels: pixels,
                                        scale: largestScale(transform),
                                        error: streaming.levelError,
                                        adaptive: true}

        // The cut visits every group for each instance. Before the root is resident the demand can
        // only lead to the root, which every instance of the primitive asks for alike. A draw still
        // takes the cut: finer clusters can be resident without the root.
        if not draw and not dag.isGroupResident(dag.root())
        {
            return .demandClusterRoot(item, meshIndex)
        }

        if not .wantedMeshClusters(item, meshIndex, view, scale)
        {
            return false
        }

        if draw
        {
            dag.keepResident(ref .meshClusterRefine, view.frustum)
            if .meshClusterRefine[dag.root()] == 0
            {
                return false
            }

            .meshClusterDraws.clear()
            discard dag.drawn(.meshClusterRefine.toSlice(), view.frustum, ref .meshClusterDraws)
            for cluster in .meshClusterDraws
            {
                .addMeshPageDraw(item, dag.clusters[cluster].slot)
            }

            return true
        }

        // A cluster is as needed as its group is refined. Ancestors are listed first: on a tie of
        // priorities, they are planned first.
        .meshClusterDemand.clear()
        dag.demandCamera(.meshClusterRefine.toSlice(), ref .meshClusterDemand)
        for number in .meshClusterDemand
        {
            let cluster = ref dag.clusters[number]
            let priority = Math.min(.meshClusterRefine[cluster.group], MeshClusterDag.RootPriority) * streamed.priority
            streaming.wantCluster(meshIndex, number, priority)
        }

        return true
    }

    // Reports whether primitive `primitive` streams a cluster hierarchy, whose clusters a caster
    // of it may draw.
    mtd const clusterCasters(primitive: u32)->bool
    {
        let streaming = .meshStreaming
        if not streaming or not streaming.hasClusters or primitive >= streaming.byPrimitive.count
        {
            return false
        }

        let meshIndex = streaming.byPrimitive[primitive]
        return meshIndex != MeshStreaming.NotStreamed and not streaming.meshes[meshIndex].clusters.isEmpty()
    }

    // Plans the casters of a dense primitive drawn by `item` in shadow view `view` by a cut of its
    // cluster hierarchy, measured in texels of the view with the error of
    // [[Prism.Renderer.setMeshShadowLevelError]], and leaves the clusters the resident ones allow
    // in `.meshClusterDraws`. The clusters the view needs stream with the camera's from the next
    // plan. False when the primitive has no hierarchy to cut, when the classic level within the
    // same error is cheaper, or when the root cannot refine: the caster draws a classic level.
    mtd shadowMeshClusters(world: *const RenderWorld, view: *const ShadowView, item: DrawItem)->bool
    {
        .gpuCulling.cpuClusterDraws += 1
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

        let streamed = ref streaming.meshes[meshIndex]
        let dag      = ref streamed.clusters
        if dag.isEmpty()
        {
            return false
        }

        let transform = world.transforms[item.instance]
        let texels    = shadowTexels(view)
        let cut       = MeshClusterView{frustum: clusterFrustum(transform, view.viewProjection, dag.groups[dag.root()].reach, world.windReach(item.instance)),
                                        transform: transform,
                                        depth: texels.depth,
                                        shadow: true,
                                        adaptive: true,
                                        pixels: texels.pixels,
                                        scale: largestScale(transform),
                                        error: .clusterShadowError(view)}
        if not .wantedMeshClusters(item, meshIndex, cut, .shadowMeasure(world, view, item.instance, item.primitive).texels)
        {
            return false
        }

        // Ancestors first, as the camera lists them.
        .demandMeshClusters(dag, cut.frustum)
        for number in .meshClusterDemand
        {
            let value = .meshClusterRefine[dag.clusters[number].group]
            streaming.shadowClusters.add({meshIndex, number, Math.min(value, MeshClusterDag.RootPriority) * streamed.priority})
        }

        if .meshClusterResident[dag.root()] == 0
        {
            return false
        }

        .meshClusterDraws.clear()
        discard dag.drawn(.meshClusterResident.toSlice(), cut.frustum, ref .meshClusterDraws)
        return true
    }

    // Hard edges expose the separation between cuts in neighboring clipmaps.
    // Split their tolerance for hard shadows. Filtered shadows keep the configured
    // caster error so they do not stream and redraw extra geometry at every level.
    mtd const clusterShadowError(view: *const ShadowView)->f32 => view.paged and not .settings.shadows.softShadows ? 0.5 * .meshShadowError : .meshShadowError

    // Replaces the camera's draws of dense primitives by the clusters of a cut of their hierarchy.
    // A view whose frame cuts on the GPU submits its pages only after publishing residency
    // ([[GpuClusterCut]]). If publication fails, keep the resident classic draws for that view.
    mtd expandClusterDraws(world: *const RenderWorld, viewProjection: Matrix4x4, screenSpace: bool, frame: maybe *const CameraFrame, pickOnly = false) fail
    {
        .meshPageDrawLevels.clear()
        .gpuCulling.classicCameraPages.clear()
        .gpuCulling.clusterViews.clear()
        .gpuCulling.clusterItems.clear()
        .gpuCulling.cutsOnGpu = false
        if let requested = frame where requested.gpuClusters
        {
            .gpuCulling.cutsOnGpu = catch .refreshClusterResidency() orelse false
            try .restoreSeedDraws(world, requested, .gpuCulling.cutsOnGpu)
            if not .gpuCulling.cutsOnGpu
            {
                return
            }
        }

        if not .meshStreaming or not .meshStreaming.hasClusters
        {
            return
        }

        let onGpu     = .gpuCulling.cutsOnGpu
        let streaming = .meshStreaming
        .meshPageDraws.clear()
        for item in .drawItems
        {
            let mirrored = world.mirrored[item.instance]
            if item.primitive >= streaming.byPrimitive.count or .gpuCulling.keepsClassicCamera(item.primitive, mirrored ? 2 : 1)
            {
                .addMeshPageDraw(deref item)
                continue
            }

            let index = streaming.byPrimitive[item.primitive]
            if index == MeshStreaming.NotStreamed
            {
                .addMeshPageDraw(deref item)
                continue
            }

            // The GPU cuts nothing without the root ([[queueClusterCut]]): while roots load, most
            // draws of a large scene stop here, before any measure.
            let cellFade = world.cellFades[item.instance] != 0
            let deformed = world.isDeformed(item.instance)
            let cutHere  = onGpu and not cellFade and not deformed
            let dag      = ref streaming.meshes[index].clusters
            if dag.isEmpty() or (cutHere and not .clusterTables.isResident(index, dag.root()))
            {
                .addMeshPageDraw(deref item)
                continue
            }

            let view = .screenMeasure(world, item.instance, item.primitive, .lodEye, .lodDepth, .lodPixels, 1)
            if not view.seen
            {
                .addMeshPageDraw(deref item)
                continue
            }

            let gpu = ref .primitives[item.primitive]
            if cutHere
            {
                if .queueClusterCut(world, deref item, viewProjection, index)
                {
                    if try .pagedCameraReady(gpu, mirrored, false, false, screenSpace)
                    {
                        continue
                    }

                    // Measure demand while the classic draw supplies coverage.
                    let cut = .gpuCulling.clusterViews.backPtr()
                    cut.flags = (cut.flags & ~Shading.CutView.Draw) | Shading.CutView.Measure
                }
            }
            else
            {
                let first = .meshPageDraws.count
                if .measureMeshClusters(world, deref item, viewProjection, index, view.scale, .lodEye, .lodPixels * .clusterScale, draw: true)
                {
                    if first == .meshPageDraws.count or pickOnly or
                       try .pagedCameraReady(gpu, mirrored, deformed and .deformation.deforms(item.primitive), cellFade, screenSpace)
                    {
                        continue
                    }

                    .meshPageDraws.resize(first)
                    .meshPageDrawLevels.resize(first)
                }
            }

            .addMeshPageDraw(deref item)
        }

        var original = #move .drawItems
        .drawItems     = #move .meshPageDraws
        .meshPageDraws = #move original
    }

    // Reserve room for drawable roots, then retain as much refinement as fits.
    // Recently needed pages are considered after the current view. Ready clusters are
    // written in hierarchy order on synchronous devices so siblings draw as one range.
    mtd pumpMeshClusters(streaming: *MeshStreaming, room: u64, spent: *u64, frame: StreamingFrameBudget) fail
    {
        // Spare resident pages already count against admission. Leave them
        // out of a settled plan so a sliced scan cannot change its inputs
        // every frame. Include them for eviction as soon as demand or room changes.
        let idleCache = streaming.retention != 0 and streaming.residentRegions == streaming.liveClusters.count and
                        streaming.liveWanted == streaming.clusterDemand.count and .clusterPages.payloadBytes <= room and
                        .clusterPages.committedBytes <= .clusterPoolLimit(room) and .meshAdmissionBytes() <= .meshMemoryBudget
        .keepPreviousClusters(streaming, idleCache)
        if let planner = streaming.planner
        {
            try .pumpClusterPlan(streaming, ref planner.clusters, unwrap planner.scheduler, room, spent, frame, poolBudget: room)
            return
        }

        let plan = ref .meshClusterPlan
        var candidateBytes = 0_u64
        plan.entries.resize(streaming.clusterDemand.count)
        for load, number in streaming.clusterDemand
        {
            let mesh    = ref streaming.meshes[load.mesh]
            let cluster = ref mesh.clusters.clusters[load.cluster]
            if cluster.resident or cluster.uploadSequence
            {
                candidateBytes += cluster.place.bytes
            }

            plan.entries[number] = captureCluster(load, mesh, cluster)
        }

        let alreadyUsed = .meshAdmissionBytes() - candidateBytes
        let poolLimit = .clusterPoolLimit(room)
        let payload = ClusterPagePool.payloadLimit(poolLimit)
        let capacity = alreadyUsed < .meshMemoryBudget ? Math.min(Math.min(room, payload), .meshMemoryBudget - alreadyUsed) : 0
        plan.capturePool(ref .clusterPages, poolLimit)
        let open = plan.closed.isEmpty() ? 0_u64 : .clusterPages.openBytes()
        plan.select(open ? Math.min(capacity, open) : capacity)

        for key in plan.order.toSlice()[plan.drop to]
        {
            let load = plan.entries[key & 0xFFFF_FFFF].load
            .dropMeshCluster(streaming, load.mesh, load.cluster)
        }

        .meshClusterUploads.clear()
        for key in plan.order.toSlice()[0 until plan.kept]
        {
            let load = plan.entries[key & 0xFFFF_FFFF].load
            let mesh = ref streaming.meshes[load.mesh]
            if not mesh.clustersFailed
            {
                .pumpMeshCluster(streaming, mesh, load, spent)
            }
        }

        Slice.sort(.meshClusterUploads.toSlice())
        for upload in .meshClusterUploads
        {
            let mesh = cast(u32, upload >> 32)
            if not streaming.meshes[mesh].clustersFailed
            {
                try .writeMeshCluster(streaming, mesh, cast(u32, upload & 0xFFFF_FFFF), poolBudget: room)
            }
        }
    }

    mtd keepPreviousClusters(streaming: *MeshStreaming, idleCache = false)
    {
        if not streaming.retiringCount and streaming.retirementPlan != streaming.plans
        {
            streaming.retirementPlan = streaming.plans
            streaming.retiringCount = streaming.liveClusters.count
        }

        let bounded = streaming.planner != null
        var visited = 0_u32
        var dropped = 0_u32
        var clock: Time.Stopwatch
        if bounded and not streaming.untimed
        {
            clock.start()
        }

        while streaming.retiringCount and streaming.liveWanted < streaming.liveClusters.count
        {
            if bounded and (visited >= streaming.slice(256) or dropped >= streaming.slice(32) or clock.elapsedMicroseconds() >= streaming.slice(500))
            {
                break
            }

            streaming.retiringCount -= 1
            let load = streaming.liveClusters[streaming.retiringCount]
            visited += 1
            let mesh    = ref streaming.meshes[load.mesh]
            let dag     = ref mesh.clusters
            let cluster = ref dag.clusters[load.cluster]
            if cluster.isWanted(streaming.plans)
            {
                continue
            }

            // Cached shadows can go several plans between cuts. Retained work ranks after
            // fresh demand, in unused room. It never extends a pending read.
            // A resident page stays as long as nothing else needs its bytes, in view or not: a
            // mesh that comes back in view draws its detail at once. The plan drops these pages
            // first, and decides which roots out of view stay ([[ClusterPlanner.keepIdleRoots]]).
            if idleCache and cluster.resident
            {
                continue
            }

            let cached = cluster.resident and (streaming.retention != 0 or mesh.priority <= 0)
            if cached or streaming.plans - cluster.needed < streaming.retention
            {
                streaming.keepCluster(load, cluster)
                continue
            }

            .dropMeshCluster(streaming, load.mesh, load.cluster)
            dropped += 1
        }

        if streaming.liveWanted == streaming.liveClusters.count
        {
            streaming.retirementPlan = streaming.plans
            streaming.retiringCount  = 0
        }

        streaming.retirementPending = not idleCache and streaming.hasPreviousClusterDemand()
    }

    // Retires a dormant mesh's pages while retaining its hierarchy for a later activation.
    internal mtd retireMeshClusters(streaming: *MeshStreaming, index: u32)
    {
        let dag = ref streaming.meshes[index].clusters
        if dag.isEmpty()
        {
            return
        }

        for ref cluster, number in dag.clusters
        {
            .dropMeshCluster(streaming, index, cast(u32, number))
            cluster.wantedBatch = 0
            cluster.priority    = 0
        }

        // Neither the old planner result nor an older GPU cut can renew these requests.
        func forget!{T}(list: *Array!{T}, mesh: u32)
        {
            var kept = 0_u64
            for sourceIndex in list.count where list[sourceIndex].mesh != mesh
            {
                list[kept] = list[sourceIndex]
                kept       += 1
            }

            list.resize(kept)
        }

        var kept = 0_u64
        for load, position in streaming.clusterDemand where load.mesh != index
        {
            if kept != position
            {
                streaming.clusterDemand[kept] = load
                streaming.meshes[load.mesh].clusters.clusters[load.cluster].demandIndex = cast(u32, kept)
            }

            kept += 1
        }

        streaming.clusterDemand.resize(kept)
        streaming.retirementPending = streaming.retirementPending and streaming.hasPreviousClusterDemand()
        forget(ref .viewState.gpuCulling.cut.demand, index)
        for view in .views where view.state
        {
            forget(ref view.state!.gpuCulling.cut.demand, index)
        }
        forget(ref streaming.shadowClusters, index)
        streaming.clusterActivity += 1
        if let planner = streaming.planner
        {
            planner.clusters.running = false
        }
    }

    mtd dropMeshCluster(streaming: *MeshStreaming, mesh: u32, number: u32)
    {
        let cluster = ref streaming.meshes[mesh].clusters.clusters[number]
        if let planner = streaming.planner
        {
            planner.clusters.retireCaptured(cluster)
        }

        streaming.untrackCluster(cluster)
        if cluster.request.isValid()
        {
            streaming.loader.release(cluster.request)
            cluster.request = {}
            cluster.mapped = null
        }

        if cluster.uploadSequence
        {
            streaming.retiredUploads.add({sequence: cluster.uploadSequence, bytes: cluster.place.bytes, page: cluster.place})
            cluster.place = {}
            cluster.uploadSequence = 0
        }

        .releaseMeshCluster(streaming, mesh, number)
    }

    mtd releaseMeshCluster(streaming: *MeshStreaming, mesh: u32, number: u32)
    {
        let cluster = ref streaming.meshes[mesh].clusters.clusters[number]
        if not cluster.resident
        {
            return
        }

        .releaseLevel(ref .meshLevels[cluster.slot])
        .meshLevelBytes -= cluster.place.bytes
        .clusterPages.release(.device, cluster.place)
        cluster.place             = {}
        cluster.resident          = false
        streaming.residentRegions -= 1
        streaming.releasedRegions += 1
        .clusterTables.markPageResidency(streaming, mesh, number)
    }

    // Requests the resource of a cluster the plan keeps, or, once it is read, lists it in
    // `.meshClusterUploads` when the upload budget admits it.
    mtd pumpMeshCluster(streaming: *MeshStreaming, mesh: *StreamedMesh, load: MeshClusterLoad, spent: *u64)
    {
        let dag     = ref mesh.clusters
        let cluster = ref dag.clusters[load.cluster]
        if cluster.resident
        {
            return
        }

        // A planned root may still be reading or transferring. It cannot
        // cover a detail page until its last sibling has been published.
        if cluster.group >= dag.groups.count or (cluster.group != dag.root() and not dag.isGroupResident(dag.root()))
        {
            return
        }

        if not cluster.request.isValid()
        {
            // The coarse cut can draw before publication, while the pack still names its old
            // generation. Wait for the replacement index before requesting any more pages.
            if mesh.packless or
               mesh.awaitingClusters or
               (mesh.stage != .Levels and mesh.stage != .Resident)
            {
                return
            }

            var mapped: maybe *MappedUpload
            if cluster.uploadReady and (streaming.pageUploads.device?.capturesTransfers() orelse false)
            {
                mapped = catch streaming.pageUploads.acquire(cluster.bytes) orelse null
            }

            cluster.requested = cluster.readPriority()
            cluster.request = requestMeshCluster(ref streaming.loader, unwrap mesh.pack, cluster, cluster.requested, mesh.profileName, mapped)
            if cluster.request.isValid()
            {
                if let upload = mapped where not upload.released.isRaised()
                {
                    cluster.mapped = upload
                }

                streaming.trackCluster(load, cluster)
            }

            return
        }

        switch streaming.loader.state(cluster.request)
        {
        case .Queued, .Reading, .Waiting:
            let priority = cluster.readPriority()
            if Math.abs(priority - cluster.requested) > MeshStreaming.PriorityStep
            {
                cluster.requested = priority
                streaming.loader.setPriority(cluster.request, priority)
            }

        case .Failed:
            if not streaming.keepEvictedLevels(load.mesh)
            {
                streaming.clusterReadFailed(mesh, load.cluster, cluster.request)
            }

            .dropMeshCluster(streaming, load.mesh, load.cluster)

        case .Ready:
            if cluster.bytes > .meshUploadRoom(deref spent)
            {
                return
            }

            deref spent += cluster.bytes
            .meshClusterUploads.add((cast(u64, load.mesh) << 32) | load.cluster)

        default:
            break
        }
    }

    // Checks the page of a cluster that was read, then writes it to the page pool.
    mtd writeMeshCluster(streaming: *MeshStreaming, meshIndex: u32, number: u32, poolBudget = Swag.U64.Max) fail
    {
        let mesh = ref streaming.meshes[meshIndex]
        if mesh.stage == .Dormant
        {
            return
        }

        let dag     = ref mesh.clusters
        let cluster = ref dag.clusters[number]
        if cluster.uploadSequence
        {
            let device = expect cast(*VulkanDevice, .device)
            if device.streamDone(cluster.uploadSequence)
            {
                if not .meshUploadFits(0)
                {
                    .dropMeshCluster(streaming, meshIndex, number)
                    return
                }

                streaming.reservedBytes -= cluster.place.bytes
                cluster.uploadSequence = 0
                .publishMeshCluster(streaming, meshIndex, number)
            }

            return
        }

        if not .meshUploadFits(cluster.poolBytes())
        {
            return
        }

        let data = streaming.loader.data(cluster.request)
        let page = catch ClusterPage.check(data)
        {
            mesh.clustersFailed = true
            .dropMeshCluster(streaming, meshIndex, number)
            return
        }

        // Its streams must be those of the primitive, whose pipelines draw it.
        let primitive   = .primitives[mesh.primitive]
        let extraSets   = (page.layout >> ClusterPage.ExtraSetShift) & 3
        let extraStride = ClusterPage.extraFloats(page.layout) * cast(u32, #sizeof(f32))
        let valid       = (not cluster.uploadReady or (page.layout & ClusterPage.WideIndices) != 0) and
                          (page.counts >> 16) * 3 == cluster.indexCount and
                          extraSets == ShaderKey{primitive.key}.extraTexCoords() and
                          extraStride == primitive.extraStride and
                          ((page.layout & ClusterPage.Colors) != 0) == ((primitive.key & ShaderKey.VertexColorBit) != 0) and
                          ((page.layout & ClusterPage.FlatNormals) != 0) == ((primitive.key & ShaderKey.FlatNormalBit) != 0)
        if not valid
        {
            mesh.clustersFailed = true
            .dropMeshCluster(streaming, meshIndex, number)
            return
        }

        let limit = .clusterPoolLimit(poolBudget)
        let room  = limit - Math.min(limit, .clusterPages.totalCommittedBytes())
        if .device is VulkanDevice as device where device.capturesTransfers()
        {
            if not device.canQueueStreamTransfer()
            {
                return
            }

            cluster.place = try .clusterPages.place(.device, data, room, ref streaming.loader, cluster.request, cluster.mapped)
            if cluster.place.chunk != ClusterPagePool.NoChunk
            {
                cluster.uploadSequence   = device.transferSequence()
                streaming.planner?.clusters.uploads.pushBack({{meshIndex, number}, cluster.uploadSequence})
                streaming.reservedBytes += cluster.place.bytes
                if cluster.mapped
                {
                    streaming.mappedPageUploadBytes += cluster.place.bytes
                }
            }

            return
        }

        cluster.place = try .clusterPages.place(.device, data, room)
        if cluster.place.chunk != ClusterPagePool.NoChunk
        {
            .publishMeshCluster(streaming, meshIndex, number)
        }
    }

    mtd publishMeshCluster(streaming: *MeshStreaming, meshIndex: u32, number: u32)
    {
        let mesh    = ref streaming.meshes[meshIndex]
        let dag     = ref mesh.clusters
        let cluster = ref dag.clusters[number]
        if cluster.slot == NoLevel
        {
            cluster.slot = cast(u32, .meshLevels.count)
            .meshLevels.add(GpuMeshLevel{})
        }

        let profile = streaming.loader.readyProfile(cluster.request, "Publish streamed cluster page")
        defer profile.finish()
        let chunk = ref .clusterPages.chunks[cluster.place.chunk]
        let error = cluster.source == MeshPageCook.NoGroup ? 0 : dag.groups[cluster.source].error
        .meshLevels[cluster.slot] = {vertices: chunk.words, indices: chunk.words, storage: chunk.storage.index,
                                     indexCount: cluster.indexCount, firstIndex: cluster.place.firstIndex(), page: cluster.place.corner(), packed: true, error: error,
                                     drawBounds: WorldBox.from(cluster.bounds), cone: cluster.cone}

        .meshLevelBytes           += cluster.place.bytes
        streaming.bytes           += cluster.bytes
        cluster.resident          = true
        if number == mesh.clusterFailed
        {
            mesh.clusterFailures = 0
        }

        // A cut refines a group once it holds every child: a page alone draws nothing new.
        dag.residency             += dag.isGroupResident(cluster.group) ? 1 : 0
        streaming.residentRegions += 1
        streaming.loadedRegions   += 1
        .clusterTables.markPageResidency(streaming, meshIndex, number)
        streaming.loader.release(cluster.request)
        cluster.request = {}
        cluster.mapped = null
    }
}
