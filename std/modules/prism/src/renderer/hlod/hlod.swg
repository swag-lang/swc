#global public

using Core, Core.Math

// Collect placements across distinct blocks so each source primitive is read,
// simplified and remapped once. Disk exports stage a small set of sources at a time.
internal struct HlodInstance
{
    group:     u64
    transform: Matrix4x4
}

internal struct HlodBatch
{
    mesh:      u32
    instances: Array!{HlodInstance}
}

internal struct HlodOutput
{
    mesh:        Mesh
    key:         Cook.Key
    cached:      bool
    cachePath:   String     // Disk exports defer cache hits until their turn to write.
    spoolOffset: u64
    spoolLength: u64
    partCount:   u64
    remaining:   u64     // Primitive instances still needed before disk publication.
    firstLayout: u64
    others:      HashTable!{u64, u64}
}

internal impl HlodOutput
{
    // Single-material blocks with one layout need no hash allocation.
    mtd partFor(key, sets: u64)->u64
        where ends .mesh.primitives
    {
        let index = .mesh.primitives.count
        if not index
        {
            .firstLayout = key
        }
        else if key == .firstLayout
        {
            return 0
        }
        else
        {
            if let found = .others.tryFind(key)
            {
                return found.value
            }

            .others.add(key, index)
        }

        var primitive = Primitive{material: cast(u32, key >> 32)}
        primitive.texCoordSets.resize(sets)
        .mesh.primitives.add(#move primitive)
        return index
    }
}

internal struct HlodBuild
{
    groups:  u64
    batches: Array!{HlodBatch}
    byMesh:  HashTable!{u32, u64}
}

internal func readHlodSource(file: *const PrimitiveFile)->Primitive fail
{
    var owned: Array!{Array!{u8}}
    for range in file.ranges
    {
        var stream = try File.openRead(range.path.toString())
        var bytes: Array!{u8}
        bytes.resize(range.size)
        if not try stream.readExactAt(range.offset, bytes.toSlice())
        {
            fail Errors.BadParameterError{"truncated HLOD geometry range"}
        }

        if range.isEncoded()
        {
            owned.add(try range.decode(bytes.toSlice()))
        }
        else
        {
            owned.add(#move bytes)
        }
    }

    var ranges: Array!{#type [..] const u8}
    for bytes in owned
    {
        ranges.add(bytes.toSlice())
    }

    return try file.decode(ranges.toSlice())
}

internal func hlodLayout(source: *const Primitive, material: u32)->u64 fail
{
    let count = source.positions.count
    if not count or
       not source.indices.count or
       source.indices.count % 3 or
       source.influences.count or
       source.targets.count or
       source.texCoordSets.count > 29
    {
        fail Errors.BadParameterError{"HLOD requires indexed static triangles with at most 29 UV sets"}
    }

    for index in source.indices where index >= count
    {
        fail Errors.BadParameterError{"HLOD triangle index exceeds the vertex count"}
    }

    var key = cast(u64, material) << 32
    let sizes: [3] u64 = [source.normals.count, source.tangents.count, source.colors.count]
    for size, index in sizes where size
    {
        if size != count
        {
            fail Errors.BadParameterError{"incomplete HLOD vertex attribute"}
        }

        key |= 1_u64 << index
    }

    for set, index in source.texCoordSets where set.count
    {
        if set.count != count
        {
            fail Errors.BadParameterError{"incomplete HLOD texture coordinates"}
        }

        key |= 8_u64 << index
    }

    return key
}

// Borrow resident geometry from the scene. Keep deferred geometry in the item
// and resolve its address only after moving the item into the staging array.
private struct HlodPrepared
{
    original:  maybe *const Primitive
    decoded:   Primitive
    key:       u64
    instances: [..] const HlodInstance = []
    vertices:  Array!{u32}     // Empty when decoded streams are already in local order.
    local:     Array!{u32}
}

private func prepareHlod(item: *HlodPrepared, source: *const Primitive, ratio, maxError: f32)
{
    let wanted  = Math.max(1_u64, cast(u64, cast(f64, source.triangleCount()) * ratio))
    let indices = source.indices.toSlice()
    if wanted < source.triangleCount()
    {
        var simplified = MeshSimplifier.create(source.positions.toSlice(), indices)
        discard simplified.reduce(wanted * 3, maxError)
        if simplified.triangles().count
        {
            remapHlod(item, source.positions.count, simplified.triangles())
            return
        }
    }

    remapHlod(item, source.positions.count, indices)
}

private func remapHlod(item: *HlodPrepared, count: u64, indices: [..] const u32)
{
    // Compact all attribute streams with the same remap, in first-use order.
    var remap: Array!{u32}
    remap.resize(count)
    item.local.reserve(indices.count)
    for index in indices
    {
        if not remap[index]
        {
            item.vertices.add(index)
            remap[index] = cast(u32, item.vertices.count)
        }

        item.local.add(remap[index] - 1)
    }
}

// The staging array owns deferred geometry. Keep only the attributes needed
// by the remapped triangles, in the same first-use order as direct emission.
private func trimHlod(item: *HlodPrepared)
{
    func gather!{T}(stream: *Array!{T}, vertices: [..] const u32)
    {
        if stream.isEmpty()
        {
            return
        }

        var compact: Array!{T}
        compact.reserve(vertices.count)
        for vertex in vertices
        {
            compact.add(stream[vertex])
        }

        deref stream = #move compact
    }

    let decoded = ref item.decoded
    decoded.indices = {}

    // A full permutation still costs one index per vertex for every staged
    // source. Apply it once here, skipping the copies for identity order.
    let vertices = item.vertices.toSlice()
    if vertices.count == decoded.positions.count
    {
        var ordered = true
        for vertex, index in vertices where vertex != index
        {
            ordered = false
            break
        }

        if ordered
        {
            item.vertices = {}
            return
        }
    }

    gather(ref decoded.positions, vertices)
    gather(ref decoded.normals, vertices)
    gather(ref decoded.tangents, vertices)
    gather(ref decoded.colors, vertices)
    for ref set in decoded.texCoordSets
    {
        gather(set, vertices)
    }

    item.vertices = {}
}

// One cursor per prepared primitive, independent of the number of placements.
private struct HlodCursor
{
    group:  u64
    source: u64
}

// Charge metadata too so even very small resident primitives have a bounded cost.
private func stagedHlodSize(item: *const HlodPrepared)->u64
{
    let flags = cast(u32, item.key & 0xFFFF_FFFF)
    return #sizeof(HlodPrepared) + #sizeof(HlodCursor) +
           hlodSize(flags, item.decoded.positions.count, item.decoded.indices.count) +
           (item.vertices.capacity + item.local.capacity) * #sizeof(u32)
}

// Merge sparse instance lists without scanning every source for every block.
// Source order breaks ties so the geometry still follows the cook key.
private func flushHlod(items: [..] HlodPrepared, outputs: [..] HlodOutput, diskCook: maybe *HlodCook) fail
{
    func compare(left, right: *const HlodCursor)->s32
    {
        if left.group != right.group
        {
            return left.group <=> right.group
        }

        return left.source <=> right.source
    }

    // A single edited block can need every source. Skip unchanged blocks
    // before queuing, so they never pay for a heap insertion or removal.
    func queueNext(cursors: *PriorityQueue!{HlodCursor}, item: *HlodPrepared, index: u64, outputs: [..] const HlodOutput)
    {
        var skip: u64
        while skip < item.instances.count and outputs[item.instances[skip].group].cached
        {
            skip += 1
        }

        if skip < item.instances.count
        {
            item.instances = item.instances[skip until item.instances.count]
            cursors.push(HlodCursor{item.instances[0].group, index})
        }
    }

    if items.count == 1
    {
        try emitHlod(outputs, ref items[0], items[0].instances, diskCook)
        return
    }

    var cursors: PriorityQueue!{HlodCursor}
    cursors.initialize(ref compare)
    cursors.reserve(items.count)
    for ref item, index in items
    {
        queueNext(ref cursors, item, index, outputs)
    }

    while not cursors.isEmpty()
    {
        let cursor = cursors.pop()
        let item   = ref items[cursor.source]
        var count  = 1_u64
        while count < item.instances.count and item.instances[count].group == cursor.group
        {
            count += 1
        }

        try emitHlod(outputs, item, item.instances[0 until count], diskCook)
        item.instances = item.instances[count until item.instances.count]
        queueNext(ref cursors, item, cursor.source, outputs)
    }
}

private func emitHlod(outputs: [..] HlodOutput, item: *const HlodPrepared, instances: [..] const HlodInstance, diskCook: maybe *HlodCook) fail
{
    let source      = item.original orelse ref item.decoded
    let vertices    = item.vertices.toSlice()
    let vertexCount = vertices.count ? vertices.count : source.positions.count
    let local       = item.local.toSlice()
    var part: u64
    for instance, index in instances
    {
        let output = ref outputs[instance.group]
        if output.cached
        {
            continue
        }

        if not index or instances[index - 1].group != instance.group
        {
            part = output.partFor(item.key, source.texCoordSets.count)
        }

        let target = ref output.mesh.primitives[part]
        if vertexCount > Swag.U32.Max - target.positions.count
        {
            fail Errors.BadParameterError{"HLOD group exceeds the vertex index range"}
        }

        let transform    = instance.transform
        let first        = cast(u32, target.positions.count)
        let determinant  = transform.determinant()
        let mirrored     = determinant < 0
        let normalMatrix = rasterNormalMatrix(transform, determinant)

        // Keep the relative lengths until shading normalizes the interpolated frame.
        for ordinal in vertexCount
        {
            let vertex = vertices.count ? cast(u64, vertices[ordinal]) : ordinal
            target.positions.add(transform.transformPoint(source.positions[vertex]))
            if source.normals.count
            {
                target.normals.add(normalMatrix.transformDirection(source.normals[vertex]))
            }

            if source.tangents.count
            {
                let tangent = source.tangents[vertex]
                let axis    = transform.transformDirection(tangent.xyz())
                target.tangents.add({axis.x, axis.y, axis.z, mirrored ? -tangent.w : tangent.w})
            }

            if source.colors.count
            {
                target.colors.add(source.colors[vertex])
            }

            for set, index in source.texCoordSets where set.count
            {
                target.texCoordSets[index].add(set[vertex])
            }
        }

        for triangle in local.count / 3
        {
            let start = triangle * 3
            target.indices.add(first + local[start])
            target.indices.add(first + local[start + (mirrored ? 2 : 1)])
            target.indices.add(first + local[start + (mirrored ? 1 : 2)])
        }

        if diskCook
        {
            output.remaining -= 1
            if not output.remaining
            {
                try diskCook.finishBlock(output)
            }
        }
    }
}

impl Scene
{
    // Builds one hierarchical level of detail for a group of static mesh placements.
    //
    // Supply transforms relative to a nearby group origin. The returned mesh owns its
    // geometry and reuses this scene's material indices. Compatible vertex layouts with
    // the same material share a draw. Append the mesh to the catalog before upload.
    //
    // The target triangle fraction per primitive is in (0, 1]. The simplifier preserves
    // borders and limits error in source mesh units to `maxError`, so it may retain
    // more triangles. A ratio of one only batches and compacts geometry.
    //
    // Uses the mesh cache configured by [[Prism.CookOptions]] and reports this call's
    // counters in cookStats when supplied. A cache miss with onDemand disabled builds
    // the requested mesh without publishing it.
    //
    // Run during asset preparation. Deferred primitives read their file ranges synchronously.
    // A CPU workspace that cannot be reserved fails with [[Prism.Cook.MemoryBudgetError]].
    // File and decode errors propagate. Invalid settings, empty groups, unknown meshes,
    // singular transforms, variants and animated geometry fail with `BadParameterError`.
    mtd const buildHlod(placements: [..] const StreamCellPlacement, ratio: f32 = 0.25, maxError: f32 = Swag.F32.Max, cook: CookOptions = {}, cookStats: maybe *Cook.CacheStats = null)->Mesh fail
    {
        var build: HlodBuild
        try build.addGroup(.meshes.count, placements)
        var generated = try build.finish(me, ratio, maxError, cook, cookStats)
        return #move generated[0].mesh
    }
}

internal impl HlodBuild
{
    mtd addGroup(meshCount: u64, placements: [..] const StreamCellPlacement) fail
    {
        if not placements.count
        {
            fail Errors.BadParameterError{"empty HLOD group"}
        }

        for placement in placements
        {
            let mesh        = placement.mesh
            let determinant = placement.transform.determinant()
            if mesh >= meshCount or
               not Math.isFinite(determinant) or
               determinant == 0 or
               placement.transform.m[0, 3] != 0 or
               placement.transform.m[1, 3] != 0 or
               placement.transform.m[2, 3] != 0 or
               placement.transform.m[3, 3] != 1
            {
                fail Errors.BadParameterError{"invalid HLOD placement"}
            }

            var batch: u64
            if let found = .byMesh.tryFind(mesh)
            {
                batch = found.value
            }
            else
            {
                batch = .batches.count
                .byMesh.add(mesh, batch)
                .batches.add(HlodBatch{mesh})
            }

            .batches[batch].instances.add(HlodInstance{.groups, placement.transform})
        }

        .groups += 1
    }

    // Bound a build before it reads deferred geometry. For a disk build,
    // simulate the blocks that coexist until their last source contribution.
    mtd const workingBytes(scene: *const Scene, simplify, spooling: bool, stagingBytes, spoolBytes: u64)->u64
    {
        var sourcePeak = 0_u64
        var blockPeak  = 0_u64
        var outputPeak = 0_u64
        var live       = 0_u64
        var remaining, blocks: Array!{u64}
        if spooling
        {
            remaining.resize(.groups)
            blocks.resize(.groups)
            for ref batch in .batches
            {
                for instance in batch.instances
                {
                    remaining[instance.group] += 1
                }
            }
        }

        for ref batch in .batches
        {
            var bytes = 0_u64
            for ref primitive in scene.meshes[batch.mesh].primitives
            {
                let file     = ref primitive.deferred
                let deferred = not file.isEmpty()
                let indices  = deferred ? file.indexCount : primitive.indices.count
                var vertices = deferred ? file.vertexCount : primitive.positions.count
                if deferred and not file.hlod and file.recipe.tangentSet != Gltf.Missing
                {
                    vertices = Math.max(vertices, indices)
                }
                let sets   = deferred ? (file.flagsStreams() ? cast(u64, file.hlodSets) : 4_u64) : primitive.texCoordSets.count
                let stride = Cook.addWorkingBytes(64, sets, 8)
                let part   = Cook.addWorkingBytes(Cook.addWorkingBytes(256, vertices, stride), indices, 4)
                bytes      = Cook.addWorkingBytes(bytes, part, 1)

                var source = deferred ? MeshCook.workingBytes(file, false) : 0_u64
                let remap  = Cook.addWorkingBytes(Cook.addWorkingBytes(0, vertices, simplify ? 320 : 16), indices, simplify ? 64 : 8)
                source     = Cook.addWorkingBytes(source, remap, 1)
                sourcePeak = Math.max(sourcePeak, source)
            }

            live = Cook.addWorkingBytes(live, batch.instances.count, bytes)
            if live == Swag.U64.Max
            {
                return live
            }
            outputPeak = Math.max(outputPeak, live)
            if not spooling
            {
                continue
            }
            for instance in batch.instances
            {
                let group = instance.group
                blocks[group] += bytes
                remaining[group] -= 1
                blockPeak = Math.max(blockPeak, blocks[group])
                if not remaining[group]
                {
                    live -= blocks[group]
                    blocks[group] = 0
                }
            }
        }

        // Growing streams can hold the old and new allocation together. The
        // largest block can also be encoded, copied and compressed as a pack.
        var total = Cook.addWorkingBytes(1024 * 1024, .groups, 512)
        total = Cook.addWorkingBytes(total, sourcePeak, 1)
        total = Cook.addWorkingBytes(total, outputPeak, 2)
        total = Cook.addWorkingBytes(total, spooling ? blockPeak : outputPeak, 4)
        total = Cook.addWorkingBytes(total, stagingBytes, 1)
        return Cook.addWorkingBytes(total, spoolBytes, 1)
    }

    mtd const finish(scene: *const Scene, ratio, maxError: f32, cook: CookOptions, cookStats: maybe *Cook.CacheStats, disk: bool = false, stagingBytes: u64 = 0, repair: [..] const bool = [], spool: maybe *HlodSpool = null)->Array!{HlodOutput} fail
    {
        if not (ratio > 0 and ratio <= 1) or not (maxError >= 0)
        {
            fail Errors.BadParameterError{"invalid HLOD reduction settings"}
        }

        var session: HlodCook
        if cook.meshes
        {
            session.cache = Renderer.openCookCache(cook)
        }

        let cache = session.cache
        session.onDemand = cache and cook.onDemand
        session.spool    = disk and (.groups > 1 or (spool and spool.standalone)) ? spool : null
        let diskWork = disk and (session.onDemand or session.spool)
        let bytes    = .workingBytes(scene, ratio < 1, session.spool != null, diskWork ? stagingBytes : 0, spool?.limit orelse 0)
        let memory   = Cook.reserveProcessCookMemory(bytes, cook.cookMemoryBudget)
        if not memory.hasValue()
        {
            if cache and not disk
            {
                let bookkeeping = Cook.reserveProcessCookMemory(Cook.addWorkingBytes(64 * 1024, .groups, 512), cook.cookMemoryBudget)
                if bookkeeping.hasValue()
                {
                    var restored: Array!{HlodOutput}
                    restored.resize(.groups)
                    var charges: Array!{Shared!{Cook.MemoryCharge}}
                    try session.restore(scene, .batches.toSlice(), restored.toSlice(), ratio, maxError,
                                        disk, repair, ref charges)
                    var complete = true
                    for ref output in restored where not output.cached
                    {
                        complete = false
                        break
                    }

                    if complete
                    {
                        if cookStats
                        {
                            deref cookStats = cache.stats()
                        }
                        return restored
                    }
                }
            }

            if cache
            {
                cache.noteLimitedCook()
            }
            if cookStats
            {
                deref cookStats = cache ? cache.stats() : Cook.CacheStats{otherCookLimited: 1}
            }
            fail Cook.MemoryBudgetError{Errors.mkString(Format.toString("HLOD could not reserve % of CPU cook memory", Format.byteSize(bytes)))}
        }

        var outputs: Array!{HlodOutput}
        outputs.resize(.groups)
        if cache
        {
            try session.restore(scene, .batches.toSlice(), outputs.toSlice(), ratio, maxError, disk, repair)
        }
        else if session.spool
        {
            // Without the cache key pass, count contributions here so the
            // last primitive can release its block to the temporary stream.
            for ref batch in .batches
            {
                let count = scene.meshes[batch.mesh].primitives.count
                for ref instance in batch.instances
                {
                    outputs[instance.group].remaining += count
                }
            }
        }

        let diskCook:     maybe *HlodCook = diskWork ? ref session : null
        var pending:      Array!{HlodPrepared}
        var pendingBytes: u64
        for ref batch in .batches
        {
            if cache
            {
                var needed = false
                for ref instance in batch.instances where not outputs[instance.group].cached
                {
                    needed = true
                    break
                }

                if not needed
                {
                    continue
                }
            }

            for ref primitive in scene.meshes[batch.mesh].primitives
            {
                if primitive.variants.count
                {
                    fail Errors.BadParameterError{"HLOD requires a fixed material"}
                }

                var item = HlodPrepared{original: primitive, instances: batch.instances.toSlice()}
                var source: *const Primitive = primitive
                if not primitive.deferred.isEmpty()
                {
                    item.original = null
                    item.decoded  = try readHlodSource(ref primitive.deferred)
                    source        = ref item.decoded
                }

                item.key = try hlodLayout(source, primitive.material)
                prepareHlod(ref item, source, ratio, maxError)
                if not diskCook or .groups == 1 or not stagingBytes
                {
                    try emitHlod(outputs.toSlice(), ref item, item.instances, diskCook)
                    continue
                }

                if not item.original
                {
                    trimHlod(ref item)
                }

                let size = stagedHlodSize(ref item)
                if pending.count and pendingBytes + size > stagingBytes
                {
                    // Keep a tail for the final batch. Flushing every source now
                    // can leave nearly complete geometry in every shared block.
                    // Drain at least half so moving the tail stays linear overall.
                    var count = 0_u64
                    while count < pending.count and (count * 2 < pending.count or pendingBytes + size > stagingBytes)
                    {
                        pendingBytes -= stagedHlodSize(ref pending[count])
                        count        += 1
                    }

                    try flushHlod(pending.toSlice()[0 until count], outputs.toSlice(), diskCook)
                    pending.remove(0, count)
                }

                pending.add(#move item)
                pendingBytes += size
                if size >= stagingBytes
                {
                    try flushHlod(pending.toSlice(), outputs.toSlice(), diskCook)
                    pending.clear()
                    pendingBytes = 0
                }
            }
        }

        try flushHlod(pending.toSlice(), outputs.toSlice(), diskCook)
        pending.clear()
        for ref output in outputs where not output.partCount and output.mesh.primitives.isEmpty()
        {
            fail Errors.BadParameterError{"the HLOD group has no triangles"}
        }

        if cache and cook.onDemand
        {
            for ref output in outputs where not output.cached
            {
                discard try HlodCook.publish(cache, output)
            }
        }

        if cookStats
        {
            deref cookStats = cache ? cache.stats() : Cook.CacheStats{}
        }

        // The disk caller still holds spool bytes and opens finished pack
        // blocks while writing the regional index. Extend admission through it.
        if disk and spool
        {
            spool.memory = memory
        }
        return outputs
    }
}
