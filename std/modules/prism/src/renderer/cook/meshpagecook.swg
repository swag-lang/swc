#global internal

using Core, Core.Math

// Head of the descriptor of the cluster hierarchy of a dense primitive, followed by its groups,
// then its clusters ([[CookedClusterGroup]], [[CookedCluster]]).
struct CookedClusterHead
{
    version:  u32
    groups:   u32
    clusters: u32
    flags:    u32
}

// A group of the cluster hierarchy: the clusters it merged and simplified, its children, and the
// bounds and error of the clusters it produced. The last group is the root: its children are the
// coarsest clusters, it produced none, and its error is the largest value.
struct CookedClusterGroup
{
    center:     Vector3
    radius:     f32     // Sphere enclosing the spheres of the groups that produced its children.
    error:      f32     // Largest error of what it produced, in the primitive's local units; at least that of its children.
    firstChild: u32     // Its children follow those of the previous group.
    childCount: u32
    spacing:    f32        // Mean projected sample spacing of an aggregate, zero on a continuous surface.
    reach:      Bounds     // Box of its children and of every group below it, which a traversal of the hierarchy skips with it (std.prism.098).
}

// A cluster of the hierarchy: at most `MeshPageCook.ClusterTriangles` triangles, drawn whole.
struct CookedCluster
{
    bounds:     Bounds
    cone:       Vector4     // Unit axis of the normals of its triangles, then the sine of their largest angle with it; a zero axis when they spread over a half space ([[MeshPageCook.normalCone]]).
    source:     u32         // Group that produced it; `MeshPageCook.NoGroup` for the clusters of the original surface.
    indexCount: u32
    bytes:      u32     // Bytes of its resource.
    reserved:   u32
}

// The cluster hierarchy of a dense primitive, cooked in memory: groups finest first, clusters by
// group, and the encoded geometry of each cluster.
struct CookedClusterDag
{
    groups:      Array!{CookedClusterGroup}
    clusters:    Array!{CookedCluster}
    parts:       Array!{Array!{u8}}
    grid:        ClusterGrid     // The grid every page quantizes to; not written to the pack.
    uploadReady: bool            // Pages use 16-bit indices and are stored raw.
}

// The distinct positions of a primitive while its hierarchy is built.
private struct PositionIndex
{
    firsts: Array!{u32}     // First vertex at the position of each vertex.
    places: Array!{u32}     // Number of the position of each vertex a triangle uses.
    count:  u32             // Positions the triangles use.
}

private impl PositionIndex
{
    // Numbers the positions in the order the clusters first use them. Files number vertices in any
    // order, which would scatter the positions of neighbouring clusters over all the memory and
    // leave no range of them to one job.
    func of(primitive: *const Primitive, clusters: [..] const ClusterBuild)->PositionIndex
    {
        var result = PositionIndex{firsts: MeshPageCook.canonicalPositions(primitive)}
        result.places.resize(result.firsts.count)
        for ref place in result.places
        {
            deref place = MeshPageCook.NoGroup
        }

        for cluster in clusters
        {
            for vertex in cluster.indices
            {
                let place = ref result.places[result.firsts[vertex]]
                if deref place == MeshPageCook.NoGroup
                {
                    deref place  = result.count
                    result.count += 1
                }

                result.places[vertex] = deref place
            }
        }

        return result
    }

    mtd free()
    {
        .firsts.free()
        .places.free()
    }
}

// A cluster while the hierarchy is built: its triangles over the vertices of the primitive.
private struct ClusterBuild
{
    indices:   Array!{u32}
    coverage:  f32                 // Twice the surface area this product represents before simplification.
    corners:   Array!{Vector3}     // Only products with displaced vertices carry positions.
    resampled: bool                // Holds separate triangles that stand for sets of leaves ([[AggregateSurface]]).
    center:    Vector3             // Sphere of the group that produced it, or of its own box.
    radius:    f32
    error:     f32
    source:    u32
}

// What simplifying one group produced: the triangles of its new clusters, and its local error.
private struct GroupBuild
{
    clusters:  Array!{ClusterBuild}
    error:     f32
    expansion: f32
    spacing:   f32
}

// Cooks the cluster hierarchy of a dense primitive (std.prism.012).
//
// Level zero cuts the triangles, in Morton order, into clusters of `ClusterTriangles`. Each pass
// then groups adjacent clusters of the current frontier, merges each group, simplifies it to
// about half with only the outer boundary of the group locked, moving the borders of what
// is many small pieces, and cuts the result into new clusters. Positions shared between groups never move, so any cut of the hierarchy where each
// group shows either its children or its products is watertight. The frontier stops when no
// group reduces; its clusters become the children of the root group.
namespace MeshPageCook
{
    const ClusterTriangles = 192_u64
    const NoGroup          = Swag.U32.Max
    const SharedPosition   = NoGroup - 1     // Owner of a position several groups of a pass hold: it is locked.
    const LayoutVersion    = 12_u32          // Aggregate cuts resample separate leaves by area.
    const UploadReadyPages = 1_u32           // All cluster resources use raw chunks and 16-bit indices.

    // Clusters a group merges: enough to reduce across inner boundaries, few enough to stay local.
    const GroupClusters    = 8_u64
    const MinGroupClusters = 3_u64
    const MaxPasses        = 32

    // Share of its area a group of leaves must keep for its collapsed edges to be drawn.
    const MinKeptArea = 0.98_f32

    // Area a resampled group covers, relative to the leaves it stands for: its triangles overlap.
    const OverlapGain = 1.05_f32

    // Share of the side of a resampled triangle a view counts as its sample spacing.
    const SampleSpacing = 1.0_f32

    // Triangles from which a static opaque primitive cooks a hierarchy rather than levels: one
    // group of clusters, the least that reduces across inner boundaries (std.prism.097).
    const MinTriangles = GroupClusters * ClusterTriangles

    // Name of the resource of the hierarchy, whose descriptor lists its groups and clusters.
    const Resource = "clusters"

    func supports(primitive: *const Primitive)->bool
    {
        if not Math.isFinite(primitive.bounds().radius())
        {
            return false
        }

        for point in primitive.positions where not Math.isFinite(point.x) or not Math.isFinite(point.y) or not Math.isFinite(point.z)
        {
            return false
        }

        return true
    }

    // Returns the name of the resource holding the geometry of cluster `cluster`.
    func clusterName(cluster: u64)->String => Format.toString("clusters.%", cluster)

    // Adds the hierarchy `dag` to `writer`: its descriptor, then one resource per cluster, the
    // children of the root first and those of every group before those of the groups that
    // produced them, so that ancestors read first.
    //
    // A resource never shares a chunk of the pack with another: each cluster reads, decompresses
    // and is checked alone, without its siblings, which a view may not need (std.prism.012).
    func writeDag(writer: *Streaming.Pack.Writer, dag: CookedClusterDag)
    {
        let descriptor = descriptorOf(dag)
        writer.add(cast(u32, CookedSection.MeshClusters), Resource, [], descriptor.toSlice())

        var parts: Array!{#type [..] const u8}
        parts.reserve(dag.parts.count)
        for part in dag.parts
        {
            parts.add(part.toSlice())
        }

        let partSlice = parts.toSlice()

        var clusters: Array!{Streaming.Pack.ResourceInput}
        if not dag.uploadReady
        {
            clusters.reserve(dag.clusters.count)
        }

        for index in dag.groups.count
        {
            let group = dag.groups.count - 1 - index
            let first = dag.groups[group].firstChild
            for child in first until first + dag.groups[group].childCount
            {
                let name = clusterName(child)
                let page = partSlice[child until child + 1]
                if dag.uploadReady
                {
                    writer.addRawBorrowed(cast(u32, CookedSection.MeshClusters), name, page[0], [])
                }
                else
                {
                    clusters.add({kind: cast(u32, CookedSection.MeshClusters), name: name, parts: page, borrow: true})
                }
            }
        }

        if not clusters.isEmpty()
        {
            writer.addBatch(clusters.toSlice())
        }
    }

    // Returns the descriptor of `dag`.
    func descriptorOf(dag: CookedClusterDag)->Array!{u8}
    {
        var result: #returntype
        let head = CookedClusterHead{LayoutVersion, cast(u32, dag.groups.count), cast(u32, dag.clusters.count), dag.uploadReady ? UploadReadyPages : 0}
        result.add(Swag.makeSlice(cast([*] const u8, ref head), #sizeof(CookedClusterHead)))
        result.add(Swag.makeSlice(cast([*] const u8, dag.groups.storage()), dag.groups.count * #sizeof(CookedClusterGroup)))
        result.add(Swag.makeSlice(cast([*] const u8, dag.clusters.storage()), dag.clusters.count * #sizeof(CookedCluster)))
        return result
    }

    // Builds the hierarchy of `primitive`, whose streams are `geometry`.
    func build(primitive: *const Primitive, head: StreamedGeometry, geometry: GeometryView, context: maybe *const Streaming.DecodeContext = null, uploadReady = false)->CookedClusterDag
    {
        if context and context.isCancelled()
        {
            return {}
        }

        let bounds   = primitive.bounds()
        let maxError = bounds.radius() * MeshCook.MaxRelativeError
        let source   = ref geometry

        // Level zero: runs of the triangles in Morton order.
        var clusters: Array!{ClusterBuild}
        var frontier: Array!{u32}
        var order = sortTriangles(primitive, bounds)
        let count = (order.count + ClusterTriangles - 1) / ClusterTriangles
        clusters.resize(count)
        frontier.resize(count)
        let leaves = clusters.storage()
        let ids    = frontier.storage()
        let keys   = order.toSlice()
        parallel for |primitive, leaves, ids, keys| run in count
        {
            let first = run * ClusterTriangles
            let end   = Math.min(keys.count, first + ClusterTriangles)
            let leaf  = ref leaves[run]
            leaf.source = NoGroup
            leaf.indices.reserve((end - first) * 3)
            var box: Bounds
            for key in keys[first until end]
            {
                let triangle = (key & 0xFFFF_FFFF) * 3
                for corner in 3_u32
                {
                    let vertex = primitive.indices[triangle + corner]
                    leaf.indices.add(vertex)
                    box.add(primitive.positions[vertex])
                }
            }

            leaf.center = box.center()
            leaf.radius = box.radius()
            ids[run]    = cast(u32, run)
        }

        order.free()

        var positions = PositionIndex.of(primitive, clusters.toSlice())

        // Each pass groups the frontier, then simplifies the groups in parallel; the results are
        // published in group order, independently of job completion.
        var groups:  Array!{CookedClusterGroup}
        var members: Array!{Array!{u32}}
        var owners:  Array!{u32}
        owners.resize(positions.count)
        for _ in MaxPasses
        {
            if context and context.isCancelled()
            {
                return {}
            }

            if frontier.count < 2
            {
                break
            }

            let ranges    = vertexRanges(clusters.toSlice(), frontier.toSlice(), positions.places.toSlice(), positions.count)
            let partition = groupClusters(clusters.toSlice(), frontier.toSlice(), positions.places.toSlice(), positions.count, bounds, ref ranges)
            assignOwners(owners.toSlice(), clusters.toSlice(), partition.toSlice(), positions.places.toSlice(), ref ranges)

            var results: Array!{GroupBuild}
            results.resize(partition.count)
            let output = ref results
            let sets   = ref partition
            let built  = ref clusters
            let shared = ref owners
            let points = ref positions
            let extent = ref bounds
            parallel for |source, output, sets, built, shared, points, maxError, extent| number in partition.count
            {
                let set = (deref sets)[number].toSlice()
                (deref output)[number] = simplifyGroup(deref source, built.toSlice(), set, shared.toSlice(), points, maxError, deref extent)
            }

            var next: Array!{u32}
            var reduced = false
            for set, number in partition
            {
                if results[number].clusters.isEmpty()
                {
                    next.add(set.toSlice())
                    continue
                }

                reduced = true
                let group  = cast(u32, groups.count)
                var record = enclosing(clusters.toSlice(), set.toSlice())
                record.error   += results[number].error
                record.radius  += results[number].expansion
                record.spacing = results[number].spacing
                for ref produced in results[number].clusters
                {
                    next.add(cast(u32, clusters.count))
                    produced.center = record.center
                    produced.radius = record.radius
                    produced.error  = record.error
                    produced.source = group
                    clusters.add(#move deref produced)
                }

                groups.add(record)
                members.add(set)
            }

            frontier = #move next
            if not reduced
            {
                break
            }
        }

        if context and context.isCancelled()
        {
            return {}
        }

        // The encoder needs the clusters, not the scratch space used to assemble them.
        positions.free()
        owners.free()

        // The root holds what no group reduced further.
        let clusterSlice = clusters.toSlice()
        var root         = enclosing(clusterSlice, frontier.toSlice())
        root.error = Swag.F32.Max
        groups.add(root)
        members.add(frontier)
        return publish(clusterSlice, groups.toSlice(), members.toSlice(), head, source, uploadReady)
    }

    // Orders the clusters by group, as children of consecutive ranges, and encodes them. Each one
    // gives its triangles back once encoded.
    private func publish(clusters: [..] ClusterBuild, groups: [..] const CookedClusterGroup, members: [..] const Array!{u32}, head: StreamedGeometry, source: *const GeometryView, uploadReady: bool)->CookedClusterDag
    {
        // Every page quantizes to the grid of the primitive, finer than its finest simplification.
        var finest = 0_f32
        for group in groups where group.error > 0 and (finest == 0 or group.error < finest)
        {
            finest = group.error
        }

        let grid = ClusterGrid.of(deref source, finest)

        // Boxes grow by a step of the grid, so their spheres by less than two: each sphere grows
        // by two steps and still encloses those of its children.
        let step = grid.positionStep()
        var result: #returntype
        var order:  Array!{u32}
        result.grid        = grid
        result.uploadReady = uploadReady
        for group, number in groups
        {
            var record = deref group
            record.firstChild = cast(u32, order.count)
            record.childCount = cast(u32, members[number].count)
            record.radius     += step * 2
            result.groups.add(record)
            order.add(members[number].toSlice())
        }

        result.clusters.resize(order.count)
        result.parts.resize(order.count)
        let output  = ref result
        let sorted  = ref order
        let header  = ref head
        let built   = clusters.buffer
        let lattice = ref grid
        parallel for |built, output, sorted, header, source, lattice, uploadReady| index in order.count
        {
            let cluster = ref built[(deref sorted)[index]]
            let part    = ref output.parts[index]
            var page: ClusterGeometry
            var view    = deref source
            if cluster.corners.count
            {
                page.head = deref header
                let stride = source.extras.count / source.vertices.count
                var remap: HashTable!{#type [4] u32, u32}
                for vertex, corner in cluster.indices
                {
                    // Resampled corners can take the attributes of one vertex at several places.
                    let point        = cluster.corners[corner]
                    let key: [4] u32 = [vertex, cast #bit (u32, point.x), cast #bit (u32, point.y), cast #bit (u32, point.z)]
                    let local        = ref remap.findOrAdd(key).value
                    if not deref local
                    {
                        var moved = source.vertices[vertex]
                        moved.position = point
                        page.vertices.add(moved)
                        deref local = cast(u32, page.vertices.count)
                        if stride
                        {
                            page.extras.add(source.extras[vertex * stride until (vertex + 1) * stride])
                        }
                    }

                    page.indices.add(deref local - 1)
                }

                view = page.view()
            }
            else
            {
                view.indices = cluster.indices.toSlice()
            }

            let bounds = encodeCluster(part, deref header, view, view.indices, deref lattice, uploadReady)
            let cone   = normalCone(view, view.indices, deref lattice)
            output.clusters[index] = {bounds: bounds, cone: cone, source: cluster.source, indexCount: cast(u32, cluster.indices.count), bytes: cast(u32, part.count)}
            cluster.indices.free()
            cluster.corners.free()
        }

        // A group reaches as far as its children and the groups that produced them: those come
        // first, finest first, so their reach is known.
        let clusterSlice = result.clusters.toSlice()
        for ref group in result.groups
        {
            for cluster in clusterSlice[group.firstChild until group.firstChild + group.childCount]
            {
                group.reach.add(cluster.bounds)
                if cluster.source != NoGroup
                {
                    group.reach.add(result.groups[cluster.source].reach)
                }
            }
        }

        return result
    }

    // Returns a group whose sphere encloses the spheres of `set`, and whose error is the largest
    // of theirs: a group is never more precise than what it merged.
    private func enclosing(clusters: [..] const ClusterBuild, set: [..] const u32)->CookedClusterGroup
    {
        var box:   Bounds
        var error: f32
        for cluster in set
        {
            let sphere = ref clusters[cluster]
            let extent = Vector3{sphere.radius, sphere.radius, sphere.radius}
            box.add(sphere.center - extent)
            box.add(sphere.center + extent)
            error = Math.max(error, sphere.error)
        }

        var result = CookedClusterGroup{center: box.center(), error: error}
        for cluster in set
        {
            let sphere = ref clusters[cluster]
            result.radius = Math.max(result.radius, (sphere.center - result.center).length() + sphere.radius)
        }

        // Rounding must not let a child sphere leak out of its parent when it is checked again.
        result.radius = result.radius * 1.0001 + 1e-6
        return result
    }

    private func twiceArea(points: [..] const Vector3, indices: [..] const u32, first: u64)->f32
    {
        let a = points[indices[first]]
        return (points[indices[first + 1]] - a).cross(points[indices[first + 2]] - a).length()
    }

    private func areaOf(points: [..] const Vector3, indices: [..] const u32)->f32
    {
        var result = 0_f32
        for triangle in indices.count / 3
        {
            result += twiceArea(points, indices, triangle * 3)
        }

        return result * 0.5
    }

    // Recover lost surface at open borders. A pinned seam stays fixed
    // without preventing the rest of the same leaf from widening.
    func preserveArea(points: [..] Vector3, before: f32, reduced, canonical: [..] const u32, locked: [..] const bool, room: f32, bounds: Bounds)->f32
    {
        var after = 0_f32
        for triangle in reduced.count / 3
        {
            after += twiceArea(points, reduced, triangle * 3)
        }

        if after <= 0 or before <= after or room <= 0 or not Math.isFinite(before)
        {
            return 0
        }

        // Interior edges cancel at both ends, including UV seams.
        var border: Array!{u32}
        border.resize(points.count)
        for t in reduced.count / 3
        {
            for j in 3_u64
            {
                let a = canonical[reduced[t * 3 + j]]
                let b = canonical[reduced[t * 3 + (j + 1) % 3]]
                border[a] ^= b
                border[b] ^= a
            }
        }

        // Move only free rim vertices. The area gradient is perpendicular
        // to the opposite edge and points away from it in the face plane.
        var offsets: Array!{Vector3}
        offsets.resize(points.count)
        for t in reduced.count / 3
        {
            let start = t * 3
            let a     = points[reduced[start]]
            let b     = points[reduced[start + 1]]
            let c     = points[reduced[start + 2]]
            let face  = (b - a).cross(c - a)
            let size  = face.length()
            if size <= 0
            {
                continue
            }

            let normal = face / size
            for j in 3_u64
            {
                let v  = reduced[start + j]
                let id = canonical[v]
                if not locked[v] and border[id] != 0
                {
                    let edge = points[reduced[start + (j + 1) % 3]] - points[reduced[start + (j + 2) % 3]]
                    offsets[id] += edge.cross(normal)
                }
            }
        }

        var slope = 0_f32
        for offset in offsets
        {
            slope += offset.lengthSquared()
        }

        if not (slope > 0)
        {
            return 0
        }

        // Surface scales quadratically under uniform expansion.
        let factor = 2 * (before - after) / (slope * (1 + Math.sqrt(before / after)))
        for ref offset, index in offsets
        {
            let size = offset.length()
            if size > 0
            {
                let p = points[index]
                deref offset *= Math.min(factor, room / size)
                offset.x     = Math.clamp(offset.x, bounds.min.x - p.x, bounds.max.x - p.x)
                offset.y     = Math.clamp(offset.y, bounds.min.y - p.y, bounds.max.y - p.y)
                offset.z     = Math.clamp(offset.z, bounds.min.z - p.z, bounds.max.z - p.z)
            }
        }

        // Cancel only the moves affecting an inverted face. Each retry
        // removes at least one move and rechecks its neighbours.
        var changed = true
        while changed
        {
            changed = false
            for t in reduced.count / 3
            {
                let i = reduced[t * 3]
                let j = reduced[t * 3 + 1]
                let k = reduced[t * 3 + 2]
                let u = ref offsets[canonical[i]]
                let v = ref offsets[canonical[j]]
                let w = ref offsets[canonical[k]]
                if deref u == Vector3.Zero and deref v == Vector3.Zero and deref w == Vector3.Zero
                {
                    continue
                }

                let ab = points[j] - points[i]
                let ac = points[k] - points[i]
                if ab.cross(ac).dot((ab + deref v - deref u).cross(ac + deref w - deref u)) <= 0
                {
                    deref u = Vector3.Zero
                    deref v = Vector3.Zero
                    deref w = Vector3.Zero
                    changed = true
                }
            }
        }

        var largest = 0_f32
        for ref point, index in points
        {
            let delta = offsets[canonical[index]]
            deref point += delta
            largest     = Math.max(largest, delta.length())
        }

        return largest
    }

    // Merges the clusters of `set`, simplifies them to about half with the positions other groups
    // share locked, and cuts the result into clusters; empty when the group does not reduce.
    private func simplifyGroup(source: GeometryView, clusters: [..] const ClusterBuild, set: [..] const u32, owners: [..] const u32, index: *const PositionIndex, maxError: f32, bounds: Bounds)->GroupBuild
    {
        var result:    #returntype
        var local:     Array!{u16}
        var vertexOf:  Array!{u32}
        var indices:   Array!{u32}
        var locked:    Array!{bool}
        var positions: Array!{Vector3}
        var indexCount = 0_u64
        var coverage   = 0_f32

        // A sheet reduced to a few triangles is mostly border too: only the original surface tells
        // leaves from it.
        var original = true
        for cluster in set
        {
            original   = original and clusters[cluster].source == NoGroup
            indexCount += clusters[cluster].indices.count
            coverage   += clusters[cluster].coverage
            if clusters[cluster].resampled
            {
                return resampleGroup(source, clusters, set, maxError)
            }
        }

        indices.reserve(indexCount)

        // Store one-based local IDs. Even a group of disjoint triangles
        // leaves at least half the slots empty, and vertexOf holds the keys.
        #assert((GroupClusters + MinGroupClusters) * ClusterTriangles * 3 <= Swag.U16.Max)
        var capacity = 2_u64
        while capacity < indexCount * 2
        {
            capacity *= 2
        }

        let shift = 32 - Math.trailingZeros(capacity)
        local.resize(capacity)
        positions.reserve(indexCount / 3)
        locked.reserve(indexCount / 3)
        vertexOf.reserve(indexCount / 3)
        var unique = true
        for cluster in set
        {
            for vertex, corner in clusters[cluster].indices
            {
                var slot = cast(u64, Hash.hash32(vertex) >> shift)
                while local[slot] and vertexOf[local[slot] - 1] != vertex
                {
                    slot = (slot + 1) & (capacity - 1)
                }

                if not local[slot]
                {
                    let corners = ref clusters[cluster].corners
                    positions.add(corners.count ? (deref corners)[corner] : source.vertices[vertex].position)

                    // Distinct source IDs that are all first at their position
                    // cannot share a position within this group.
                    unique = unique and index.firsts[vertex] == vertex
                    locked.add(owners[index.places[vertex]] == SharedPosition)
                    vertexOf.add(vertex)
                    local[slot] = cast(u16, vertexOf.count)
                }

                indices.add(cast(u32, local[slot]) - 1)
            }
        }

        var view = source
        view.indices = indices.toSlice()
        var simplifier = unique
                         ? MeshSimplifier.createUnique(positions.toSlice(), view.indices, locked.toSlice())
                         : weldedSimplifier(positions.toSlice(), view, locked.toSlice(), vertexOf.toSlice())
        let target    = indices.count / 6 * 3
        let reached   = simplifier.reduce(target, maxError)
        let aggregate = coverage > 0 or simplifier.isAggregate() or (original and simplifier.isMostlyBorder())
        if not reached and aggregate
        {
            // Leaves and grass are pieces that are all border. Moving it reduces them as long as it
            // keeps their surface; then the triangles that are left each stand for several.
            let before = areaOf(positions.toSlice(), simplifier.triangles())
            simplifier.preserveOutline = true
            simplifier.relax()
            let kept    = simplifier.reduce(target, maxError)
            let after   = areaOf(positions.toSlice(), simplifier.triangles())
            let spacing = Math.sqrt(before / cast(f32, Math.max(target / 3, 1)))
            if not kept or after < before * MinKeptArea or simplifier.error() > spacing
            {
                return resampleGroup(source, clusters, set, maxError)
            }
        }

        let reduced = simplifier.triangles()
        if not reduced.count or cast(f32, reduced.count) > cast(f32, indices.count) * MeshCook.LevelShare
        {
            return result
        }

        result.error = simplifier.error()
        if aggregate or coverage > 0
        {
            var start = 0_u64
            for cluster in set
            {
                let page = ref clusters[cluster]
                if not page.coverage
                {
                    for triangle in page.indices.count / 3
                    {
                        coverage += twiceArea(positions.toSlice(), indices.toSlice(), start + triangle * 3)
                    }
                }

                start += page.indices.count
            }

            // Evaluate the triangles that would actually replace the children.
            // Coverage stores twice their area. Mean absolute cosine is 1/2.
            let reach = Math.sqrt(coverage / cast(f32, reduced.count / 3))
            result.spacing   = reach * 0.5
            result.expansion = preserveArea(positions.toSlice(), coverage, reduced, simplifier.canonical.toSlice(), locked.toSlice(), Math.min(reach, maxError - result.error), bounds)
            result.error     += result.expansion
        }

        // Cut the result in Morton order into clusters of balanced sizes.
        var box: Bounds
        for index in reduced
        {
            box.add(positions[index])
        }

        let triangles  = reduced.count / 3
        let order      = mortonOrder(positions.toSlice(), reduced, box)
        let orderSlice = order.toSlice()
        let count      = (triangles + ClusterTriangles - 1) / ClusterTriangles
        result.clusters.reserve(count)
        for part in count
        {
            let start = part * triangles / count
            let end   = (part + 1) * triangles / count
            var cluster: ClusterBuild
            cluster.indices.reserve((end - start) * 3)
            var moved = false
            for key in orderSlice[start until end]
            {
                let triangle = (key & 0xFFFF_FFFF) * 3
                for corner in 3_u32
                {
                    let local  = reduced[triangle + corner]
                    let vertex = vertexOf[local]
                    if not moved and positions[local] != source.vertices[vertex].position
                    {
                        moved = true
                        cluster.corners.reserve((end - start) * 3)
                        for prior in cluster.indices
                        {
                            cluster.corners.add(source.vertices[prior].position)
                        }
                    }

                    if moved
                    {
                        cluster.corners.add(positions[local])
                    }

                    cluster.indices.add(vertex)
                }
            }

            cluster.coverage = coverage * (cast(f32, end - start) / cast(f32, triangles))
            result.clusters.add(#move cluster)
        }

        return result
    }

    // Replaces the triangles of `set` by half as many that cover the same surface.
    private func resampleGroup(source: GeometryView, clusters: [..] const ClusterBuild, set: [..] const u32, maxError: f32)->GroupBuild
    {
        var result:  #returntype
        var surface: AggregateSurface
        var covered = 0_f32
        for cluster in set
        {
            let page  = ref clusters[cluster]
            let known = surface.area
            for triangle in page.indices.count / 3
            {
                var points:  [3] Vector3
                var sources: [3] u32
                for corner in 3_u32
                {
                    let at = triangle * 3 + corner
                    sources[corner] = page.indices[at]
                    points[corner]  = page.corners.count ? page.corners[at] : source.vertices[page.indices[at]].position
                }

                surface.add(points, sources)
            }

            covered += page.coverage > 0 ? page.coverage * 0.5 : surface.area - known
        }

        // One cluster is the least a group can become.
        let target = surface.count() / 4 * 2
        if not target
        {
            return result
        }

        let reduced = surface.resampled(target, covered * OverlapGain / surface.area)

        // It draws the primitive from afar as a few rectangles, whose corners may be as far from
        // their centre as those of the primitive.
        if reduced.error > maxError * 2 or not reduced.surface.count()
        {
            return result
        }

        let output    = ref reduced.surface
        let triangles = output.count()
        let count     = (triangles + ClusterTriangles - 1) / ClusterTriangles
        covered        *= reduced.visible
        result.error   = reduced.error
        result.spacing = Math.sqrt(covered / cast(f32, triangles)) * SampleSpacing
        for part in count
        {
            let start = part * triangles / count * 3
            let end   = (part + 1) * triangles / count * 3
            var cluster: ClusterBuild
            cluster.resampled = true
            cluster.coverage  = covered * 2 * (cast(f32, end - start) / cast(f32, triangles * 3))
            cluster.indices.add(output.vertices.toSlice()[start until end])
            cluster.corners.add(output.corners.toSlice()[start until end])
            result.clusters.add(#move cluster)
        }

        return result
    }

    // Hash both endpoints as a struct. The integer hash folds a packed pair with XOR,
    // sending half the horizontal edges of a regular grid to one bucket.
    private struct Edge
    {
        low:  u32
        high: u32
    }

    // Most vertices have only a few neighbours with a larger index. Keep
    // their first owners together and use the table for wider fans.
    private struct EdgeOwners
    {
        high:   [4] u32
        owners: [4] u32
    }

    #[Swag.Inline]
    private func firstOwner(rows: [..] EdgeOwners, overflow: *HashTable!{Edge, u32}, low, high, slot: u32)->u32
    {
        if rows.count
        {
            let row = ref rows[low]
            for i in 4
            {
                if row.high[i] == high
                {
                    return row.owners[i]
                }

                // Distinct ordered endpoints imply high is never zero.
                if not row.high[i]
                {
                    row.high[i]   = high
                    row.owners[i] = slot
                    return slot
                }
            }
        }

        let found = overflow.findOrAdd({low, high})
        if not found.value
        {
            found.value = slot + 1
        }

        return found.value - 1
    }

    // One bit per vertex range touched by a cluster. Both edge counts and group ownership
    // are written by the job that owns the corresponding contiguous rows.
    private struct VertexRanges
    {
        masks: Array!{u32}
        shift: u32
        count: u64
    }

    private func vertexRanges(clusters: [..] const ClusterBuild, frontier, places: [..] const u32, placeCount: u64)->VertexRanges
    {
        const MinParallelClusters = 1024
        if frontier.count < MinParallelClusters or placeCount > frontier.count * ClusterTriangles * 2
        {
            return {}
        }

        let workers = Swag.workerCount()
        if workers < 2
        {
            return {}
        }

        // More ranges than workers allow uneven vertex densities to share the pool.
        let target = Math.min(cast(u64, workers) * 4, 32)
        let shift  = cast(u32, Math.bitWidth((placeCount - 1) / target))
        let count  = ((placeCount - 1) >> shift) + 1
        var result: VertexRanges
        result.masks.resizeUninitialized(clusters.count)
        let masks = result.masks.storage()
        parallel for |clusters, frontier, places, masks, shift| slot in frontier.count
        {
            let cluster = frontier[slot]
            var mask    = 0_u32
            for vertex in clusters[cluster].indices
            {
                mask |= 1_u32 << (places[vertex] >> shift)
            }

            masks[cluster] = mask
        }

        // Heavily interleaved vertex IDs would make every job scan the same clusters.
        var corners, visits = 0_u64
        for cluster in frontier
        {
            let count = clusters[cluster].indices.count
            corners += count
            visits  += count * Math.countOnes(masks[cluster])
        }

        const MaxScans = 3
        if visits > corners * MaxScans
        {
            return {}
        }

        result.shift = shift
        result.count = count
        return result
    }

    private func assignOwners(owners: [..] u32, clusters: [..] const ClusterBuild, sets: [..] const Array!{u32}, places: [..] const u32, ranges: *const VertexRanges)
    {
        if not ranges.count
        {
            markOwners!{false}(owners, clusters, sets, places, [], 0, 0)
            return
        }

        let output = ref owners
        let built  = ref clusters
        let groups = ref sets
        let points = ref places
        let masks  = ref ranges.masks
        let width  = 1_u64 << ranges.shift
        parallel for |output, built, groups, points, masks, width| index in ranges.count
        {
            let first = index * width
            let end   = Math.min(first + width, (deref output).count)
            markOwners!{true}((deref output)[first until end], deref built, deref groups, deref points, masks.toSlice(), cast(u32, first), 1_u32 << index)
        }
    }

    private func markOwners!{RANGED: bool}(owners: [..] u32, clusters: [..] const ClusterBuild, sets: [..] const Array!{u32}, places, masks: [..] const u32, first, bit: u32)
    {
        for ref owner in owners
        {
            deref owner = NoGroup
        }

        let end = first + owners.count
        for set, number in sets
        {
            for cluster in set
            {
                #static if RANGED
                {
                    if not (masks[cluster] & bit)
                    {
                        continue
                    }
                }

                for vertex in clusters[cluster].indices
                {
                    let position = places[vertex]
                    #static if RANGED
                    {
                        if position < first or position >= end
                        {
                            continue
                        }
                    }

                    let owner = ref owners[position - first]
                    if deref owner == NoGroup
                    {
                        deref owner = cast(u32, number)
                    }
                    else if deref owner != number
                    {
                        deref owner = SharedPosition
                    }
                }
            }
        }
    }

    #[Swag.Inline]
    private func countEdge!{RANGED: bool}(rows: [..] EdgeOwners, edges, pairs: *HashTable!{Edge, u32}, a, b, own, begin: u32, end: u64)
    {
        if a == b
        {
            return
        }

        let low  = Math.min(a, b)
        let high = Math.max(a, b)
        #static if RANGED
        {
            if low < begin or low >= end
            {
                return
            }
        }

        let first = firstOwner(rows, edges, low - begin, high, own)
        if first != own
        {
            pairs.findOrAdd({first, own}).value += 1
        }
    }

    private func countClusterEdges!{RANGED: bool}(clusters: [..] const ClusterBuild, frontier, places, masks: [..] const u32, owners: [..] EdgeOwners, pairs: *HashTable!{Edge, u32}, begin, bit: u32)
    {
        var edges: HashTable!{Edge, u32}
        if not owners.count
        {
            edges.reserve(frontier.count * ClusterTriangles * 3)
        }

        let end = begin + owners.count
        for cluster, slot in frontier
        {
            #static if RANGED
            {
                if not (masks[cluster] & bit)
                {
                    continue
                }
            }

            let indices = clusters[cluster].indices.toSlice()
            let own     = cast(u32, slot)
            for triangle in indices.count / 3
            {
                let a = places[indices[triangle * 3]]
                let b = places[indices[triangle * 3 + 1]]
                let c = places[indices[triangle * 3 + 2]]
                countEdge!{RANGED}(owners, ref edges, pairs, a, b, own, begin, end)
                countEdge!{RANGED}(owners, ref edges, pairs, b, c, own, begin, end)
                countEdge!{RANGED}(owners, ref edges, pairs, c, a, own, begin, end)
            }
        }
    }

    private func clusterPairs(clusters: [..] const ClusterBuild, frontier, places: [..] const u32, placeCount: u64, ranges: *const VertexRanges)->HashTable!{Edge, u32}
    {
        var pairs: #returntype
        var rows:  Array!{EdgeOwners}
        if not ranges.count
        {
            // Direct rows suit the first reductions. Coarse levels use sparse edges.
            if placeCount <= frontier.count * ClusterTriangles * 2
            {
                rows.resize(placeCount)
            }

            countClusterEdges!{false}(clusters, frontier, places, [], rows.toSlice(), ref pairs, 0, 0)
            return pairs
        }

        var partial: Array!{HashTable!{Edge, u32}}
        partial.resize(ranges.count)
        rows.resizeUninitialized(placeCount)
        let output = partial.storage()
        let shared = ref rows
        let masks  = ref ranges.masks
        let built  = ref clusters
        let active = ref frontier
        let points = ref places
        let width  = 1_u64 << ranges.shift
        parallel for |built, active, points, masks, shared, output, width| index in ranges.count
        {
            let first  = index * width
            let end    = Math.min(first + width, shared.count)
            let owners = shared.toSlice()[first until end]
            Memory.set(owners.buffer, 0, owners.count * #sizeof(EdgeOwners))

            // Each edge belongs to one job, which sees its cluster slots in frontier order.
            countClusterEdges!{true}(deref built, deref active, deref points, masks.toSlice(), owners, ref output[index], cast(u32, first), 1_u32 << index)
        }

        var entries = 0_u64
        for stripe in partial
        {
            entries += stripe.count
        }

        pairs.reserve(entries)
        for stripe in partial
        {
            for key, weight in stripe
            {
                pairs.findOrAdd(key).value += weight
            }
        }

        return pairs
    }

    // Splits the frontier into groups of adjacent clusters, in the Morton order of their centers:
    // each group grows from its first free cluster by the free neighbour sharing the most edges
    // with it, the nearest one on a tie. A group left too small joins its best neighbour group.
    private func groupClusters(clusters: [..] const ClusterBuild, frontier, places: [..] const u32, placeCount: u64, bounds: Bounds, ranges: *const VertexRanges)->Array!{Array!{u32}}
    {
        let pairs = clusterPairs(clusters, frontier, places, placeCount, ranges)

        // Neighbours of each slot, in a deterministic order.
        var keys: Array!{u64}
        for key, _ in pairs
        {
            keys.add((cast(u64, key.low) << 32) | key.high)
        }

        Slice.sort(keys.toSlice())
        var firsts: Array!{u32}
        firsts.resize(frontier.count + 1)
        for key in keys
        {
            firsts[key >> 32]         += 1
            firsts[key & 0xFFFF_FFFF] += 1
        }

        var total = 0_u32
        for ref first in firsts
        {
            let count = deref first
            deref first = total
            total       += count
        }

        var neighbours: Array!{u32}
        var weights:    Array!{u32}
        var cursors:    Array!{u32}
        neighbours.resize(total)
        weights.resize(total)
        cursors.add(firsts.toSlice())
        for key in keys
        {
            let a      = cast(u32, key >> 32)
            let b      = cast(u32, key & 0xFFFF_FFFF)
            let weight = pairs.find({a, b}).value
            neighbours[cursors[a]] = b
            weights[cursors[a]]    = weight
            cursors[a]             += 1
            neighbours[cursors[b]] = a
            weights[cursors[b]]    = weight
            cursors[b]             += 1
        }

        // Grow the groups from the seeds in spatial order.
        var centers: Array!{Vector3}
        for cluster in frontier
        {
            centers.add(clusters[cluster].center)
        }

        let seeds = mortonOrder(centers.toSlice(), [], bounds)
        var groupOf: Array!{u32}
        groupOf.resize(frontier.count)
        for ref group in groupOf
        {
            deref group = NoGroup
        }

        var sets:       Array!{Array!{u32}}
        var candidates: Array!{u64}
        var scores:     Array!{u32}
        var nearby:     Array!{u32}
        scores.resize(frontier.count)
        for key in seeds
        {
            let seed = cast(u32, key & 0xFFFF_FFFF)
            if groupOf[seed] != NoGroup
            {
                continue
            }

            let number = cast(u32, sets.count)
            var set: Array!{u32}
            var sum    = centers[seed]
            set.add(seed)
            groupOf[seed] = number
            while set.count < GroupClusters
            {
                // Only the newest member contributes new edges. Visit each
                // free neighbour once, in order of its first appearance.
                let member = set.back()
                for entry in firsts[member] until firsts[member + 1]
                {
                    let candidate = neighbours[entry]
                    if groupOf[candidate] != NoGroup
                    {
                        continue
                    }

                    if not scores[candidate]
                    {
                        nearby.add(candidate)
                    }

                    scores[candidate] += weights[entry]
                }

                let middle   = sum / cast(f32, set.count)
                var best     = NoGroup
                var weight   = 0_u32
                var distance = Swag.F32.Max
                for candidate in nearby where groupOf[candidate] == NoGroup
                {
                    let away = (centers[candidate] - middle).lengthSquared()
                    if scores[candidate] > weight or
                       (scores[candidate] == weight and (away < distance or (away == distance and candidate < best)))
                    {
                        best     = candidate
                        weight   = scores[candidate]
                        distance = away
                    }
                }

                if best == NoGroup
                {
                    break
                }

                set.add(best)
                sum += centers[best]
                groupOf[best] = number
            }

            for candidate in nearby
            {
                scores[candidate] = 0
            }

            nearby.clear()
            sets.add(#move set)
        }

        // A small group joins the neighbour group it shares the most edges with.
        for number in sets.count where sets[number].count and sets[number].count < MinGroupClusters
        {
            candidates.clear()
            for member in sets[number]
            {
                for entry in firsts[member] until firsts[member + 1] where groupOf[neighbours[entry]] != number
                {
                    candidates.add((cast(u64, groupOf[neighbours[entry]]) << 32) | weights[entry])
                }
            }

            Slice.sort(candidates.toSlice())
            var best   = NoGroup
            var weight = 0_u32
            var start  = 0_u64
            while start < candidates.count
            {
                let candidate = cast(u32, candidates[start] >> 32)
                var shared    = 0_u32
                var end       = start
                while end < candidates.count and cast(u32, candidates[end] >> 32) == candidate
                {
                    shared += cast(u32, candidates[end] & 0xFFFF_FFFF)
                    end    += 1
                }

                if shared > weight and sets[candidate].count + sets[number].count <= GroupClusters + MinGroupClusters
                {
                    best   = candidate
                    weight = shared
                }

                start = end
            }

            if best == NoGroup
            {
                continue
            }

            let moved = #move sets[number]
            for member in moved
            {
                groupOf[member] = best
                sets[best].add(member)
            }
        }

        // Clusters of separate leaves share few edges. Fill groups with those next to each other in space.
        var open = NoGroup
        for number in sets.count where sets[number].count and sets[number].count < MinGroupClusters
        {
            var separate = true
            for slot in sets[number]
            {
                separate = separate and clusters[frontier[slot]].coverage > 0
            }

            if not separate
            {
                continue
            }

            if open == NoGroup or sets[open].count + sets[number].count > GroupClusters
            {
                open = cast(u32, number)
                continue
            }

            let moved = #move sets[number]
            sets[open].add(moved.toSlice())
        }

        // Back to cluster numbers, without the emptied groups.
        var result: #returntype
        for set in sets where set.count
        {
            var group: Array!{u32}
            for slot in set
            {
                group.add(frontier[slot])
            }

            result.add(#move group)
        }

        return result
    }

    private func spread(value: u32)->u32
    {
        var bits = (value | (value << 16)) & 0x0300_00FF
        bits = (bits | (bits << 8)) & 0x0300_F00F
        bits = (bits | (bits << 4)) & 0x030C_30C3
        return (bits | (bits << 2)) & 0x0924_9249
    }

    private func mortonCode(offset: Vector3, scale: f64)->u32
    {
        let x = cast(u32, Math.clamp(cast(f64, offset.x) * scale, 0, 1023))
        let y = cast(u32, Math.clamp(cast(f64, offset.y) * scale, 0, 1023))
        let z = cast(u32, Math.clamp(cast(f64, offset.z) * scale, 0, 1023))
        return spread(x) | (spread(y) << 1) | (spread(z) << 2)
    }

    private func writeMortonKeys(points: [..] const Vector3, indices: [..] const u32, origin: Vector3, scale: f64, output: [*] u64, first, end: u64)
    {
        for item in first until end
        {
            var center: Vector3
            if indices.count
            {
                let a = points[indices[item * 3]]
                let b = points[indices[item * 3 + 1]]
                let c = points[indices[item * 3 + 2]]
                center = a + ((b - a) + (c - a)) / 3
            }
            else
            {
                center = points[item]
            }

            output[item] = (cast(u64, mortonCode(center - origin, scale)) << 32) | item
        }
    }

    // Sorts the triangles `indices` draws over `points` by the Morton code of their centers, or
    // the points themselves when `indices` is empty. Ties keep the source order, so the result
    // stays deterministic on a plane or when many centers coincide.
    func mortonOrder(points: [..] const Vector3, indices: [..] const u32, bounds: Bounds)->Array!{u64}
    {
        var result: #returntype
        let count = indices.count ? indices.count / 3 : points.count

        // Use the longest axis for all points to keep thin surfaces compact.
        let box   = bounds.size()
        let side  = Math.max(box.x, Math.max(box.y, box.z))
        let scale = side > 0 ? 1023 / cast(f64, side) : 0
        result.resize(count)
        let output = result.storage()
        let origin = bounds.min
        if count >= 65536
        {
            // Each run writes the original item index, including across ties.
            const Run = 4096_u64
            let minimum = ref origin
            parallel for |points, indices, minimum, scale, output, count| run in (count + Run - 1) / Run
            {
                let first = run * Run
                writeMortonKeys(points, indices, deref minimum, scale, output, first, Math.min(first + Run, count))
            }
        }
        else
        {
            writeMortonKeys(points, indices, origin, scale, output, 0, count)
        }

        var scratch: Array!{u64}
        sortMeshKeys(result.toSlice(), ref scratch)
        return result
    }

    private func sortTriangles(primitive: *const Primitive, bounds: Bounds)->Array!{u64}
        => mortonOrder(primitive.positions.toSlice(), primitive.indices.toSlice(), bounds)

    // Returns, for each vertex, the first vertex at the same position, so that a position split by
    // a UV or normal seam is one position for grouping and locking.
    func canonicalPositions(primitive: *const Primitive)->Array!{u32}
        => canonicalLargePagePositions(primitive.positions.toSlice())

    // Returns the normal cone of the triangles `indices` over `source`, which the task stage tests
    // against the eye to skip a cluster whose triangles all face away (`shaders/forward.swg`):
    // the unit axis, the mean of the unit normals rounded to single precision, then the sine of
    // the largest angle between it and the normal of a triangle, rounded up. The normals are those
    // of the triangles' planes, of counterclockwise winding, in double precision; a triangle
    // without area has none. The triangles are those a page decodes to on `grid`, which can turn a
    // thin one the other way. The axis is zero when no triangle has area, or when the normals
    // spread so far that the cone would hardly ever cull.
    func normalCone(source: GeometryView, indices: [..] const u32, grid: ClusterGrid)->Vector4
    {
        // Returns the unit normal of the triangle from `indices[first]`, zero without area.
        func normalOf(source: GeometryView, indices: [..] const u32, grid: ClusterGrid, first: u64)->struct {x: f64, y: f64, z: f64}
        {
            let a      = grid.position(source.vertices[indices[first]].position)
            let b      = grid.position(source.vertices[indices[first + 1]].position)
            let c      = grid.position(source.vertices[indices[first + 2]].position)
            let ux     = cast(f64, b.x) - a.x
            let uy     = cast(f64, b.y) - a.y
            let uz     = cast(f64, b.z) - a.z
            let vx     = cast(f64, c.x) - a.x
            let vy     = cast(f64, c.y) - a.y
            let vz     = cast(f64, c.z) - a.z
            let nx     = uy * vz - uz * vy
            let ny     = uz * vx - ux * vz
            let nz     = ux * vy - uy * vx
            let length = Math.sqrt(nx * nx + ny * ny + nz * nz)
            return length > 0 ? {nx / length, ny / length, nz / length} : {0, 0, 0}
        }

        var sumX, sumY, sumZ = 0_f64
        for triangle in indices.count / 3
        {
            let normal = normalOf(source, indices, grid, triangle * 3)
            sumX += normal.x
            sumY += normal.y
            sumZ += normal.z
        }

        let sum = Math.sqrt(sumX * sumX + sumY * sumY + sumZ * sumZ)
        if sum <= 0
        {
            return {}
        }

        // The angles are measured from the axis the shader reads.
        let axis   = Vector3{cast(f32, sumX / sum), cast(f32, sumY / sum), cast(f32, sumZ / sum)}
        let length = Math.sqrt(cast(f64, axis.x) * axis.x + cast(f64, axis.y) * axis.y + cast(f64, axis.z) * axis.z)
        var lowest = 1_f64
        for triangle in indices.count / 3
        {
            let normal = normalOf(source, indices, grid, triangle * 3)
            if normal.x != 0 or normal.y != 0 or normal.z != 0
            {
                lowest = Math.min(lowest, (normal.x * axis.x + normal.y * axis.y + normal.z * axis.z) / length)
            }
        }

        const MinCosine = 0.1_f64
        if lowest < MinCosine
        {
            return {}
        }

        let sine = Math.min(Math.sqrt(1 - lowest * lowest) + 1e-5, 1)
        return {axis.x, axis.y, axis.z, cast(f32, sine)}
    }

    // Reports whether `cone` is a normal cone [[normalCone]] may have cooked.
    func validCone(cone: Vector4)->bool
    {
        if not Math.isFinite(cone.x) or
           not Math.isFinite(cone.y) or
           not Math.isFinite(cone.z) or
           not Math.isFinite(cone.w)
        {
            return false
        }

        let length = cone.x * cone.x + cone.y * cone.y + cone.z * cone.z
        return length == 0 or (Math.abs(length - 1) < 1e-3 and cone.w >= 0 and cone.w <= 1)
    }

    // Encodes the cluster drawn by `indices` over `source` as a page on `grid`, with only the
    // vertices it uses, and returns its box, grown by a step of the grid so that it holds the
    // quantized positions.
    private func encodeCluster(output: *Array!{u8}, head: StreamedGeometry, source: GeometryView, indices: [..] const u32, grid: ClusterGrid, uploadReady: bool)->Bounds
    {
        var result: #returntype

        // Every triangle can contribute three distinct source IDs.
        // Store one-based slots and verify collisions against the source list.
        const Capacity = 1024_u64
        #assert(ClusterTriangles * 3 < Capacity)
        var slots:    [Capacity] u16
        var vertexOf: [ClusterTriangles * 3] u32
        var remapped: [ClusterTriangles * 3] u32
        var count = 0_u64
        for vertex, index in indices
        {
            var slot = cast(u64, Hash.hash32(vertex)) & (Capacity - 1)
            while slots[slot] and vertexOf[slots[slot] - 1] != vertex
            {
                slot = (slot + 1) & (Capacity - 1)
            }

            if not slots[slot]
            {
                vertexOf[count] = vertex
                count           += 1
                slots[slot]     = cast(u16, count)
                result.add(source.vertices[vertex].position)
            }

            remapped[index] = cast(u32, slots[slot]) - 1
        }

        var view = source
        view.indices = remapped[0 until indices.count]
        ClusterPage.encode(output, head, view, vertexOf[0 until count], grid, forceWideIndices: uploadReady)
        let step = grid.positionStep()
        result.min -= Vector3{step, step, step}
        result.max += Vector3{step, step, step}
        return result
    }
}
