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

    // Cooks the levels of detail of `dag` in memory, finest first, each the merge of the
    // clusters its cut draws.
    func cook(dag: CookedClusterDag)->CookedMesh fail
    {
        var result: #returntype
        var drawn:  Array!{u32}
        var parts:  Array!{[..] const u8}
        let groups   = dag.groups.toSlice()
        let clusters = dag.clusters.toSlice()
        for level in levelsOf(groups, clusters)
        {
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

    // Appends to `output` the streamed geometry of the clusters whose resources are `parts`, as
    // one geometry: their vertices one after the other, each index moved to its own cluster's.
    // The vertices the clusters share stay apart at the same positions, so the merge is as
    // watertight as the cut.
    func merge(output: *Array!{u8}, parts: [..] [..] const u8) fail
    {
        var head:     StreamedGeometry
        var box:      Bounds
        var vertices: Array!{Vertex}
        var extras:   Array!{f32}
        var indices:  Array!{u32}
        for part, number in parts
        {
            let geometry = try geometryOf(part)
            let stride   = geometry.head.extraSets * 2 + (geometry.head.hasColors ? 4 : 0)
            if number == 0
            {
                head = geometry.head
            }

            if geometry.head.extraSets != head.extraSets or
               geometry.head.hasColors != head.hasColors or
               geometry.head.flatNormals != head.flatNormals or
               geometry.head.extraCount != geometry.head.vertexCount * stride
            {
                fail Errors.InvalidFormatError{"the clusters of a level of detail hold different vertex streams"}
            }

            let first = cast(u32, vertices.count)
            for index in geometry.view.indices
            {
                if index >= geometry.view.vertices.count
                {
                    fail Errors.InvalidFormatError{"a cluster of a level of detail indexes a vertex it does not hold"}
                }

                indices.add(first + index)
            }

            for vertex in geometry.view.vertices
            {
                box.add(vertex.position)
            }

            vertices.add(geometry.view.vertices)
            extras.add(geometry.view.extras)
        }

        head.center = box.center()
        let view = GeometryView{vertices: vertices.toSlice(),
                                extras: extras.toSlice(),
                                indices: indices.toSlice(),
                                extraSets: head.extraSets,
                                hasColors: head.hasColors,
                                flatNormals: head.flatNormals}
        encodeGeometry(output, head, view)
    }
}
