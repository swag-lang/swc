#global public

using Core, Core.Math

// One occupied node of a sparse HLOD grid. All levels share the base grid origin.
struct HlodCell
{
    public
    {
        origin:     WorldCell       // Lowest X and Z in base cells, aligned to the node width.
        level:      u8              // Width is two to this power in base cells. Leaves start at zero.
        placements: Array!{StreamCellPlacement}     // Mesh placements relative to the node origin.
        children:   Array!{u64}     // Indices into the level used to generate this node.
    }
}

// Compare only packed mesh indices and matrix elements, with no padding.
#assert(#sizeof(StreamCellPlacement) == #sizeof(u32) + 16 * #sizeof(f32))

private func placementBytes(placements: [..] const StreamCellPlacement)->[..] const u8
{
    return Swag.makeSlice(cast([*] const u8, placements.buffer), placements.count * #sizeof(StreamCellPlacement))
}

private func collectHlodPlacements(parent: *const HlodCell, cells: [..] const HlodCell, cellSize: u32, placements: *Array!{StreamCellPlacement})
{
    placements.clear()
    for index in parent.children
    {
        let child = ref cells[index]
        let dx    = cast(f32, child.origin.x - parent.origin.x) * cast(f32, cellSize)
        let dz    = cast(f32, child.origin.z - parent.origin.z) * cast(f32, cellSize)
        for placement in child.placements
        {
            var local = StreamCellPlacement{placement.mesh, placement.transform}
            local.transform.m[3, 0] += dx
            local.transform.m[3, 2] += dz
            placements.add(local)
        }
    }
}

impl Scene
{
    // Groups occupied cells in aligned two-by-two blocks and appends their proxy meshes.
    //
    // Supply one level at a time, before renderer upload. Use the same nonzero base
    // cell size as [[Prism.WorldStreaming.setGridOrigin]] throughout. Parents appear
    // in first encounter order. Feed the returned nodes to the next call for a coarser
    // level. Blocks with identical ordered mesh indices and bitwise identical local
    // transforms can share a proxy mesh. Each node keeps its own origin and children.
    // Only occupied nodes are visited, even across gaps spanning billions of cells.
    // Each source primitive is decoded and simplified at most once per call, even
    // when its placements differ across blocks.
    //
    // The cook cache stores each distinct block independently. Supply cookStats to
    // collect this call's counters. Cache options follow [[Prism.Scene.buildHlod]].
    // The regional file remains usable after the cache is cleared.
    //
    // With a nonempty storagePath, writes a new regional file and appends only
    // file-backed mesh descriptors. The destination must not exist. The index
    // budget defaults to 64 MiB, excluding geometry. Prism checks the minimum
    // index size before cooking and the actual size before writing. Reopen with
    // [[Prism.Scene.loadHlodLevel]] in a later session. File errors propagate.
    //
    // For disk exports, `stagingBytes` targets the memory used to group source
    // primitives (8 MiB by default), even with caching disabled. Zero processes one
    // primitive at a time. A larger primitive runs alone. The target excludes
    // unfinished output meshes, temporary work and the regional index.
    // When several meshes are generated, finished blocks without local packs
    // use a separate buffer flushed to a temporary file beside the destination
    // at the smaller of stagingBytes and 8 MiB. Zero writes each block at once.
    //
    // Fails with BadParameterError for empty input, repeated or misaligned origins,
    // mixed levels, levels above 30 or an exhausted mesh index range. Geometry settings
    // and errors follow [[Prism.Scene.buildHlod]]. A failure leaves the scene unchanged.
    mtd buildHlodLevel(cells: [..] const HlodCell, cellSize: u32, ratio: f32 = 0.25, maxError: f32 = Swag.F32.Max, storagePath: string = "", maxIndexBytes: u64 = 64 * 1024 * 1024, cook: CookOptions = {}, cookStats: maybe *Cook.CacheStats = null, stagingBytes: u64 = 8 * 1024 * 1024)->Array!{HlodCell} fail
        where ends .meshes
    {
        if not cells.count or not cellSize or cells[0].level > 30
        {
            fail Errors.BadParameterError{"invalid HLOD grid size or level"}
        }

        let level = cells[0].level
        let width = 1_u32 << level
        let mask  = width - 1
        var groups:  HashTable!{u64, u64}
        var parents: Array!{HlodCell}
        for ref cell, index in cells
        {
            let x = cast #bit (u32, cell.origin.x)
            let z = cast #bit (u32, cell.origin.z)
            if cell.level != level or not cell.placements.count or ((x | z) & mask)
            {
                fail Errors.BadParameterError{"invalid or duplicate HLOD cell"}
            }

            let origin = WorldCell{cast #bit (s32, x & ~width), cast #bit (s32, z & ~width)}
            let key    = origin.id()
            if let found = groups.tryFind(key)
            {
                // Aligned siblings have only four possible origins. Check the
                // existing children instead of indexing every leaf a second time.
                let parent = ref parents[found.value]
                for child in parent.children where cells[child].origin.id() == cell.origin.id()
                {
                    fail Errors.BadParameterError{"invalid or duplicate HLOD cell"}
                }

                parent.children.add(index)
                continue
            }

            if storagePath.count
            {
                try checkHlodIndex(parents.count + 1, 1, maxIndexBytes)
            }

            groups.add(key, parents.count)
            var parent = HlodCell{origin, level + 1}
            parent.children.add(index)
            parents.add(#move parent)
        }

        groups = {}

        // Keep only a representative parent index per layout. Reconstruct its
        // local transforms on a hash hit to verify equality without retaining a
        // second copy of the entire level. Collisions can only miss a reuse.
        var build:   HlodBuild
        var layouts: HashTable!{u64, u64}
        var placements, candidate: Array!{StreamCellPlacement}
        for index in parents.count
        {
            collectHlodPlacements(ref parents[index], cells, cellSize, ref placements)
            let bytes = placementBytes(placements.toSlice())
            let key   = Hash.xxHash64(bytes)
            if let found = layouts.tryFind(key)
            {
                let first = ref parents[found.value]
                collectHlodPlacements(first, cells, cellSize, ref candidate)
                if placementBytes(candidate.toSlice()) == bytes
                {
                    let shared = first.placements[0]
                    parents[index].placements.add(shared)
                    continue
                }
            }
            else
            {
                layouts.add(key, index)
            }

            // Each distinct layout needs at least one primitive record.
            if storagePath.count
            {
                try checkHlodIndex(parents.count, build.groups + 1, maxIndexBytes)
            }

            if .meshes.count + build.groups >= NoMesh
            {
                fail Errors.BadParameterError{"too many HLOD meshes"}
            }

            let mesh = cast(u32, .meshes.count + build.groups)
            try build.addGroup(.meshes.count, placements.toSlice())
            parents[index].placements.add(StreamCellPlacement{mesh, Matrix4x4.createIdentity()})
        }

        // The cook and any retry only need the grouped instances.
        layouts    = {}
        placements = {}
        candidate  = {}
        var spool     = HlodSpool{destination: storagePath, limit: Math.min(stagingBytes, 8_u64 * 1024 * 1024)}
        var generated = try build.finish(me, ratio, maxError, cook, cookStats, storagePath.count != 0, stagingBytes, spool: ref spool)
        if storagePath.count
        {
            let parentSlice = parents.toSlice()
            var descriptors: Array!{Mesh}
            var repair:      Array!{bool}
            if not try writeHlodLevel(storagePath, cellSize, me, parentSlice, ref generated, maxIndexBytes, ref repair, ref descriptors, ref spool)
            {
                // Recheck failed blocks through the normal cooker. Keep healthy
                // blocks deferred and use the same staging budget for rebuilds.
                spool.reset()
                generated = try build.finish(me, ratio, maxError, cook, cookStats, true, stagingBytes, repair.toSlice(), ref spool)
                if not try writeHlodLevel(storagePath,
                                          cellSize,
                                          me,
                                          parentSlice,
                                          ref generated,
                                          maxIndexBytes,
                                          descriptors: ref descriptors,
                                          spool: ref spool)
                {
                    // Snapshot each hit and rebuilt block before another eviction.
                    spool.reset()
                    spool.standalone = true
                    generated        = try build.finish(me, ratio, maxError, cook, cookStats, true, stagingBytes, spool: ref spool)
                    discard try writeHlodLevel(storagePath,
                                               cellSize,
                                               me,
                                               parentSlice,
                                               ref generated,
                                               maxIndexBytes,
                                               descriptors: ref descriptors,
                                               spool: ref spool)
                }
            }

            // Publication ends the retry window. Release instance batches before
            // growing the scene and reserve large additions in one allocation.
            build = {}
            if descriptors.count > .meshes.capacity
            {
                .meshes.reserve(.meshes.count + descriptors.count)
            }

            // The parents already carry scene-relative mesh indices. Attach
            // the published ranges without reading and expanding the grid again.
            for ref mesh in descriptors
            {
                .meshes.add(#move deref mesh)
            }

            return parents
        }

        for ref output in generated
        {
            .meshes.add(#move output.mesh)
        }

        return parents
    }
}

impl WorldStreaming
{
    // Prefetches a grid node with an engine-assigned key unique across all levels.
    //
    // A parent and its first child may share their origin. Give each a distinct ID
    // for [[Prism.WorldStreaming.advanceDetail]]. Registration and errors follow
    // [[Prism.WorldStreaming.prefetchCell]].
    mtd prefetchHlod(id: u64, cell: *const HlodCell) fail
    {
        try .registerCell(id, cell.placements.toSlice(), true, cell.origin)
    }
}
