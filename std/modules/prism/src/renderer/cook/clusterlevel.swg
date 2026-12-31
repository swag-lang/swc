#global internal

using Core, Core.Math

// A level of detail of a dense primitive cooked as a cluster hierarchy: a fixed cut of the
// hierarchy, the same everywhere on the primitive (std.prism.097).
//
// The pack of such a primitive holds the hierarchy alone, no chain of classic levels. Whatever
// needs a whole level of detail - the camera before its clusters arrive or where a cut of its own
// saves too little, the shadow casters, the proxy of the traced scene, picking, the renderers
// without a cluster path - takes one of these cuts, read from the clusters it draws and merged
// into one geometry. The cut at `threshold` refines every group whose error is above it: it draws
// each child of such a group that the original surface holds or that a group whose error is not
// above it produced. Errors never decrease toward the root, so the refined groups are closed
// toward it, and the cut is watertight as every cut of the hierarchy is.
struct ClusterLevel
{
    threshold:  f32     // Error a group must exceed to be refined.
    error:      f32     // Largest error of the clusters it draws, in the primitive's local units.
    indexCount: u32
    bytes:      u64     // Bytes of the resources of those clusters.
}

impl ClusterLevel
{
    // Threshold of the cut drawing the original surface: below every error.
    const Original = -1_f32

    // Returns the levels of detail of the hierarchy whose groups, finest first, are `groups` and
    // whose clusters are `clusters`, finest first: the original surface, then cuts each holding
    // about the same share of the triangles of the one before, at most half, down to the children
    // of the root. At most `MeshCook.MaxLevels`.
    func levelsOf!{G, C}(groups: [..] const G, clusters: [..] const C)->Array!{ClusterLevel}
    {
        // A cluster is drawn by the cuts whose threshold lies from the error of the group that
        // produced it, below every error for the original surface, up to that of its parent: one
        // event where it enters, one where it leaves, sorted by threshold.
        var keys:   Array!{u64}
        var values: Array!{f32}
        var deltas: Array!{s64}
        for group in groups
        {
            for child in group.firstChild until group.firstChild + group.childCount
            {
                let cluster = ref clusters[child]
                let enters  = cluster.source == MeshPageCook.NoGroup ? Original : groups[cluster.source].error
                keys.add((cast(u64, orderedBits(enters)) << 32) | values.count)
                values.add(enters)
                deltas.add(cast(s64, cluster.indexCount))
                keys.add((cast(u64, orderedBits(group.error)) << 32) | values.count)
                values.add(group.error)
                deltas.add(-cast(s64, cluster.indexCount))
            }
        }

        Slice.sort(keys.toSlice())

        // Indices of the cut at each distinct threshold, finest first. The last threshold, that
        // of the root, draws nothing; the one before it draws the children of the root.
        var thresholds: Array!{f32}
        var counts:     Array!{u64}
        var count = 0_s64
        for key, at in keys
        {
            let event = key & 0xFFFF_FFFF
            count += deltas[event]
            if at + 1 == keys.count or (keys[at + 1] >> 32) != (key >> 32)
            {
                thresholds.add(values[event])
                counts.add(cast(u64, count))
            }
        }

        // Each cut holds at most `share` of the indices of the one before, the share that reaches
        // the children of the root within the levels allowed.
        let coarsest = thresholds.count - 2
        let original = cast(f64, counts[0])
        let steps    = cast(f64, MeshCook.MaxLevels - 1)
        let share    = Math.max(0.5, Math.pow(cast(f64, counts[coarsest]) / original, 1 / steps))
        var chosen: Array!{u64}
        chosen.add(0)
        for candidate in 1 until coarsest + 1
        {
            if chosen.count + 1 >= MeshCook.MaxLevels
            {
                break
            }

            if cast(f64, counts[candidate]) <= cast(f64, counts[chosen.back()]) * share
            {
                chosen.add(candidate)
            }
        }

        // The coarsest level is the children of the root, which every cut of a view draws first.
        // It replaces the last level when it saves too little over it, or when no room is left.
        if chosen.back() != coarsest
        {
            let last  = chosen.back()
            let close = cast(f32, counts[coarsest]) > cast(f32, counts[last]) * MeshCook.LevelShare
            if last and (close or chosen.count >= MeshCook.MaxLevels)
            {
                chosen[chosen.count - 1] = coarsest
            }
            else
            {
                chosen.add(coarsest)
            }
        }

        var result: #returntype
        for index in chosen
        {
            var level = ClusterLevel{threshold: thresholds[index], indexCount: cast(u32, counts[index])}
            for group in groups where group.error > level.threshold
            {
                for child in group.firstChild until group.firstChild + group.childCount
                {
                    let cluster = ref clusters[child]
                    if cluster.source == MeshPageCook.NoGroup
                    {
                        level.bytes += cast(u64, cluster.bytes)
                    }
                    else if groups[cluster.source].error <= level.threshold
                    {
                        level.bytes += cast(u64, cluster.bytes)
                        level.error = Math.max(level.error, groups[cluster.source].error)
                    }
                }
            }

            result.add(level)
        }

        return result
    }

    // Adds to `output` the clusters the cut at `threshold` draws, by group, finest first.
    func clustersOf!{G, C}(groups: [..] const G, clusters: [..] const C, threshold: f32, output: *Array!{u32})
        where ends output
    {
        for group in groups where group.error > threshold
        {
            for child in group.firstChild until group.firstChild + group.childCount
            {
                let source = clusters[child].source
                if source == MeshPageCook.NoGroup or groups[source].error <= threshold
                {
                    output.add(child)
                }
            }
        }
    }

    // Cooks the cuts of `dag` in memory, finest first. A base-only delivery keeps the
    // descriptions of the finer cuts and leaves their geometry in the cluster pages.
    func cook(dag: CookedClusterDag, context: maybe *const Streaming.DecodeContext = null, baseOnly = false)->CookedMesh fail
    {
        var result: #returntype
        if dag.groups.isEmpty()
        {
            return result
        }

        if baseOnly
        {
            // Validate generated pages even when no initial cut decodes them.
            const Streams = ClusterPage.Colors | ClusterPage.FlatNormals | (3_u32 << ClusterPage.ExtraSetShift)
            var layout = 0_u32
            for part, index in dag.parts
            {
                if context and context.isCancelled()
                {
                    return {}
                }

                let page = try ClusterPage.check(part.toSlice())
                if index and (page.layout & Streams) != layout
                {
                    fail Errors.InvalidFormatError{"the clusters of a level of detail hold different vertex streams"}
                }

                layout = page.layout & Streams
            }
        }

        var drawn: Array!{u32}
        var parts: Array!{#type [..] const u8}
        let groups   = dag.groups.toSlice()
        let clusters = dag.clusters.toSlice()
        let levels   = levelsOf(groups, clusters)
        for level, index in levels
        {
            if context and context.isCancelled()
            {
                return {}
            }

            if baseOnly and index + 1 < levels.count
            {
                result.infos.add(CookedMeshLevel{level.bytes, level.indexCount, level.error})
                continue
            }

            drawn.clear()
            parts.clear()
            clustersOf(groups, clusters, level.threshold, ref drawn)
            for cluster in drawn
            {
                parts.add(dag.parts[cluster].toSlice())
            }

            var bytes: Array!{u8}
            try merge(ref bytes, parts.toSlice())
            result.infos.add(CookedMeshLevel{bytes.count, level.indexCount, level.error})
            result.levels.add(#move bytes)
        }

        return result
    }

    // Appends to `output` the streamed geometry of the clusters whose pages are `parts`
    // ([[ClusterPage]]), as one geometry: their vertices one after the other, each index moved to
    // its own cluster's. A vertex that an earlier cluster of the cut holds with the same position,
    // attributes and second stream, as the vertices on the border of two clusters are, is shared
    // rather than repeated: the clusters quantize to the grid of the primitive, so such vertices
    // decode to the same bits, and the merge is as watertight as the cut.
    func merge(output: *Array!{u8}, parts: [..] const ([..] const u8), distant = false) fail
    {
        var head:     StreamedGeometry
        var box:      Bounds
        var vertices: Array!{Vertex}
        var extras:   Array!{f32}
        var indices:  Array!{u32}
        var shared:   HashTable!{u64, u32}     // First vertex of each hash of the bytes of a vertex, plus one.
        var local:    Array!{u32}
        for part, number in parts
        {
            let geometry = try ClusterPage.decode(part)
            let stride   = cast(u64, geometry.head.extraSets * 2 + (geometry.head.hasColors ? 4 : 0))
            if number == 0
            {
                head = geometry.head
            }

            if geometry.head.extraSets != head.extraSets or
               geometry.head.hasColors != head.hasColors or
               geometry.head.flatNormals != head.flatNormals
            {
                fail Errors.InvalidFormatError{"the clusters of a level of detail hold different vertex streams"}
            }

            local.clear()
            for vertex, at in geometry.vertices
            {
                let extra = geometry.extras.toSlice()[at * stride until (at + 1) * stride]
                var hash  = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref vertex), #sizeof(Vertex)))
                if stride
                {
                    hash = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, extra.buffer), stride * #sizeof(f32)), hash)
                }

                let found = shared.findOrAdd(hash)
                if found.value
                {
                    let first = found.value - 1
                    if Memory.compare(ref vertices[first], ref vertex, #sizeof(Vertex)) == 0 and
                       (not stride or Memory.compare(ref extras[first * stride], extra.buffer, stride * #sizeof(f32)) == 0)
                    {
                        local.add(first)
                        continue
                    }
                }

                // A collision keeps its own copy; the table still names the first vertex.
                if not found.value
                {
                    found.value = cast(u32, vertices.count) + 1
                }

                local.add(cast(u32, vertices.count))
                vertices.add(vertex)
                extras.add(extra)
                box.add(vertex.position)
            }

            for index in geometry.indices
            {
                indices.add(local[index])
            }
        }

        // The weld is over: the encoding reads only the merged streams.
        shared.free()
        local.free()
        head.center = box.center()
        let view = GeometryView{vertices: vertices.toSlice(),
                                extras: extras.toSlice(),
                                indices: indices.toSlice(),
                                extraSets: head.extraSets,
                                hasColors: head.hasColors,
                                flatNormals: head.flatNormals}
        encodeGeometry(output, head, view)
        if distant
        {
            let proxy = DistantMesh.build(view, head.center)
            if proxy.indices.count and proxy.indices.count * 2 < view.indices.count
            {
                output.add(Swag.makeSlice(cast([*] const u8, proxy.indices.toSlice().buffer), proxy.indices.count * #sizeof(u32)))
                output.add(Swag.makeSlice(cast([*] const u8, ref proxy.error), #sizeof(f32)))
            }
        }
    }
}
