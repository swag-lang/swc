#global internal

using Core, Core.Math

// The record of each instance slot of a world on the GPU, which the draws of a frame read
// ([[Shading.DrawConstants]]), and what keeps it in step with the world's change log.
//
// The table also mirrors what the instance culling pass reads ([[GpuCulling]]): the box, mesh
// and flags of each slot ([[CullRecord]]), a hierarchy of boxes over its live undeformed slots
// ([[InstanceTree]], std.prism.135), the local box of each primitive and the primitives of each
// mesh, and counts, for each mesh, the live slots that place it, so that the pass's lists can be
// sized without walking the slots. The pass tests the nodes of the hierarchy from the top down
// before the slots: a node out of view or hidden leaves its slots out without reading them, so a
// world costs the pass little more than its visible part, whatever the order of its slots. The
// boxes of the nodes above a slot that changes are taken again.
//
// A renderer keeps two: the preparation of a frame writes one while the passes of the frame
// before read the other, and frames drawn one after the other keep writing the same one.
struct DrawTable
{
    buffer:   ElementArray                      // Each instance's `Shading.DrawConstants`.
    records:  Array!{Shading.DrawConstants}     // Staging of `buffer`, as last uploaded, kept between frames.
    revision: u64                               // Transform revision mirrored by the table.
    cursor:   ChangeCursor                      // Change log of the world the table mirrors, read up to here.
    changes:  Array!{u32}                       // Slots the world changed since `cursor`.
    dirty:    DirtyRecords                      // Records of `records` to write to `buffer`.
    ranges:   Array!{DrawTableRange}            // Changed records reported by each update job.

    // What the instance culling pass reads.
    cullBuffer:     ElementArray           // Each instance's `CullRecord`.
    cullRecords:    Array!{CullRecord}     // Staging of `cullBuffer`, as last uploaded.
    cullDirty:      DirtyRecords           // Records of `cullRecords` to write to `cullBuffer`.
    tree:           InstanceTree           // The hierarchy of boxes over the slots of `cullRecords`.
    meshCounts:     Array!{u32}            // Live slots that place each mesh undeformed, at `mesh * 2`, plus one when mirrored.
    primitiveBoxes: ElementArray           // Local box of each primitive, center then half extents.
    meshPrimitives: ElementArray           // First primitive of each mesh, then the primitive count, as words.
    catalogStale:   bool                   // Whether the two arrays above must be written again.
    cullCurrent:    bool                   // Whether the three arrays above hold the culling of `records`.
}

// First changed draw record and one past the last, zero when nothing changed.
private struct DrawTableRange
{
    first, end: u64
}

impl DrawTable
{
    const DrawHeadroom = 4 * 1024 * 1024_u64 / #sizeof(Vector4)
    const CullHeadroom = 1024 * 1024_u64 / #sizeof(Vector4)
    const DrawElements = #sizeof(Shading.DrawConstants) / #sizeof(Vector4)

    // Writes the records of the instance slots whose transforms or deformation ranges changed.
    // The world's change log names those slots. Without a usable cursor, compare every slot.
    //
    // With `culling`, also writes what the instance culling pass reads. Without it, the table
    // releases that copy and writes it whole when a frame culls on the GPU again.
    mtd upload(device: IDevice, world: *const RenderWorld, culling = false, profiler: maybe *FrameProfiler = null, parent: ProfileJob = {}) fail
    {
        let count    = world.slotCount()
        let revision = world.placementRevision
        if not count or (revision and revision == .revision and culling == .cullCurrent)
        {
            return
        }

        // A failed GPU write invalidates the snapshot used to detect changes on the next frame.
        defer #fail
        {
            .records.clear()
            .revision = 0
            .cursor   = {}
            .dirty.markAll()
        }

        .changes.clear()
        if .records.count and world.changedSlots(.cursor, ref .changes)
        {
            .refreshChanged(world)
        }
        else
        {
            .refreshAll(world)
        }

        let records = Swag.makeSlice(cast([*] const Vector4, cast(*const void, .records.storage())), count * DrawElements)
        try .dirty.write(device, ref .buffer, records, DrawElements, DrawHeadroom)

        if culling
        {
            const PerCull = #sizeof(CullRecord) / #sizeof(Vector4)
            scope
            {
                let building = profiler?.beginJob("draw table hierarchy", parent) orelse ProfileJob{}
                defer profiler?.endJob(building)
                .tree.update(.cullRecords.toSlice(), ref .cullDirty)
            }

            let culls = Swag.makeSlice(cast([*] const Vector4, cast(*const void, .cullRecords.storage())), count * PerCull)
            try .cullDirty.write(device, ref .cullBuffer, culls, PerCull, CullHeadroom)
            try .tree.write(device)
            if .catalogStale
            {
                try .writeCatalog(device, world)
            }
        }
        else
        {
            .releaseCulling(device)
        }

        .cullCurrent = culling

        .revision = revision
        .cursor   = world.changeCursor()
    }

    // Destroys the table on `device`; the next upload writes every record again.
    mtd release(device: IDevice)
    {
        .buffer.release(device)
        .releaseCulling(device)
        .records.clear()
        .cullRecords.clear()
        .meshCounts.clear()
        .revision = 0
        .cursor   = {}
        .dirty.markAll()
    }

    // Releases the GPU copy of what the instance culling pass reads, to be written whole again.
    private mtd releaseCulling(device: IDevice)
    {
        .cullBuffer.release(device)
        .tree.release(device)
        .primitiveBoxes.release(device)
        .meshPrimitives.release(device)
        .cullDirty.markAll()
        .catalogStale = true
        .cullCurrent  = false
    }

    // Updates the records of the slots in `changes`, and of the slots past the previous count.
    private mtd refreshChanged(world: *const RenderWorld)
    {
        let count    = world.slotCount()
        let uploaded = Math.min(.records.count, count)
        .records.resize(count)
        if count * DrawElements > .buffer.count
        {
            .dirty.markAll()
        }

        for slot in .changes where slot < uploaded
        {
            if .records[slot].refresh(world, slot, uploaded: true)
            {
                .dirty.mark(slot)
            }
        }

        const Block = 512_u64
        if count - uploaded >= 32768
        {
            let draws = .records.toSlice()
            parallel for |world, draws, uploaded, count| block in (count - uploaded + Block - 1) / Block
            {
                let first = uploaded + block * Block
                discard refreshRange(world, draws, uploaded, first, Math.min(first + Block, count))
            }
        }
        else
        {
            discard refreshRange(world, .records.toSlice(), uploaded, uploaded, count)
        }

        if not .dirty.whole
        {
            for slot in uploaded until count
            {
                .dirty.mark(slot)
            }
        }

        // The slots dropped from the end of the world no longer count for their mesh.
        for slot in count until .cullRecords.count
        {
            .countSlot(.cullRecords[slot], -1)
        }

        let culled = Math.min(.cullRecords.count, count)
        .cullRecords.resize(count)
        for slot in .changes where slot < culled
        {
            .refreshCull(world, slot)
        }

        for slot in culled until count
        {
            let record = CullRecord.of(world, slot)
            .cullRecords[slot] = record
            .countSlot(record, 1)
            .cullDirty.mark(slot)
        }
    }

    // Updates the culling record of slot `slot`, and the counts of the meshes it places before
    // and after, when it changed.
    private mtd refreshCull(world: *const RenderWorld, slot: u64)
    {
        let record = CullRecord.of(world, slot)
        if Memory.bytesEqual(ref .cullRecords[slot], ref record)
        {
            return
        }

        .countSlot(.cullRecords[slot], -1)
        .countSlot(record, 1)
        .cullRecords[slot] = record
        .cullDirty.mark(slot)
    }

    // Adds `step` to the count of the mesh `record` places, when it counts: a live, undeformed slot.
    private mtd countSlot(record: CullRecord, step: s32)
    {
        if record.mesh == NoMesh or record.flags & CullRecord.Deformed
        {
            return
        }

        let index = cast(u64, record.mesh) * 2 + (record.flags & CullRecord.Mirrored)
        if index >= .meshCounts.count
        {
            .meshCounts.resize(index + 1)
        }

        .meshCounts[index] = cast(u32, cast(s32, .meshCounts[index]) + step)
    }

    // Rewrites the culling record of every slot and the counts of every mesh, and marks the
    // catalog of the world's meshes to be written.
    private mtd refreshAllCulls(world: *const RenderWorld)
    {
        let count = world.slotCount()
        .cullRecords.resize(count)
        .meshCounts.clear()
        .meshCounts.resize(world.meshBoxes.count * 2)
        for slot in count
        {
            .cullRecords[slot] = CullRecord.of(world, slot)
            .countSlot(.cullRecords[slot], 1)
        }

        .cullDirty.markAll()
        .catalogStale = true
    }

    // Writes the local box of every primitive of the world and the primitives of each mesh.
    private mtd writeCatalog(device: IDevice, world: *const RenderWorld) fail
    {
        var boxes: Array!{Vector4}
        boxes.reserve(world.primitiveBoxes.count * 2)
        for box in world.primitiveBoxes
        {
            boxes.add({box.center.x, box.center.y, box.center.z, 0})
            boxes.add({box.extent.x, box.extent.y, box.extent.z, 0})
        }

        // Four words to an element, the last one padded.
        var words: Array!{u32}
        words.add(world.meshFirst.toSlice())
        while words.count % 4
        {
            words.add(0)
        }

        try .primitiveBoxes.write(device, boxes.toSlice())
        try .meshPrimitives.write(device, Swag.makeSlice(cast([*] const Vector4, cast(*const void, words.storage())), words.count / 4))
        .catalogStale = false
    }

    // Compares every slot with its record, and marks the changed ones as one range from the first
    // to the last.
    private mtd refreshAll(world: *const RenderWorld)
    {
        // Records past the previous count are new.
        let count    = world.slotCount()
        let uploaded = .records.count
        .records.resize(count)
        let draws   = .records.toSlice()
        var changed = DrawTableRange{count, 0}

        const BatchSize = 32768_u64
        let workers = cast(u64, Swag.workerCount())
        if count >= 2 * BatchSize and workers > 1
        {
            let jobs   = Math.min((count + BatchSize - 1) / BatchSize, workers * 2)
            let stride = (count + jobs - 1) / jobs
            if .ranges.count < jobs
            {
                .ranges.resize(jobs)
            }

            let ranges = .ranges.toSlice()[0 until jobs]
            parallel for |world, draws, uploaded, ranges, stride, count| job in jobs
            {
                let first = job * stride
                ranges[job] = refreshRange(world, draws, uploaded, first, Math.min(first + stride, count))
            }

            for range in ranges
            {
                changed.first = Math.min(changed.first, range.first)
                changed.end   = Math.max(changed.end, range.end)
            }
        }
        else
        {
            changed = refreshRange(world, draws, uploaded, 0, count)
        }

        .refreshAllCulls(world)
        if not changed.end
        {
            return
        }

        // A wide range is written whole rather than sorted record by record.
        if changed.end - changed.first > count / 4
        {
            .dirty.markAll()
            return
        }

        for slot in changed.first until changed.end
        {
            .dirty.mark(slot)
        }
    }

    // Updates one range of slots, returning the span of the records that changed.
    private func refreshRange(world: *const RenderWorld, draws: [..] Shading.DrawConstants, uploaded, first, end: u64)->DrawTableRange
    {
        var changed = DrawTableRange{draws.count, 0}
        for index in first until end
        {
            if draws[index].refresh(world, index, uploaded: index < uploaded)
            {
                changed.first = Math.min(changed.first, index)
                changed.end   = index + 1
            }
        }

        return changed
    }
}
