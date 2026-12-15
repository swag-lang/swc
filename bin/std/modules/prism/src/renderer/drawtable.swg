#global internal

using Core, Core.Math

// The record of each instance slot of a world on the GPU, which the draws of a frame read
// ([[DrawRecord]]), and what keeps it in step with the world's change log.
//
// A renderer keeps two: the preparation of a frame writes one while the passes of the frame
// before read the other, and frames drawn one after the other keep writing the same one.
struct DrawTable
{
    buffer:   ElementArray                // Each instance's `DrawRecord`.
    records:  Array!{DrawRecord}          // Staging of `buffer`, as last uploaded, kept between frames.
    revision: u64                         // Transform revision mirrored by the table.
    cursor:   ChangeCursor                // Change log of the world the table mirrors, read up to here.
    changes:  Array!{u32}                 // Slots the world changed since `cursor`.
    dirty:    DirtyRecords                // Records of `records` to write to `buffer`.
    ranges:   Array!{DrawTableRange}      // Changed records reported by each update job.
}

// First changed draw record and one past the last, zero when nothing changed.
private struct DrawTableRange
{
    first, end: u64
}

impl DrawTable
{
    // Writes the records of the instance slots whose transforms or deformation ranges changed.
    // The world's change log names those slots. Without a usable cursor, compare every slot.
    mtd upload(device: IDevice, world: *const RenderWorld) fail
    {
        let count    = world.slotCount()
        let revision = world.placementRevision
        if not count or (revision and revision == .revision)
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

        const PerRecord = #sizeof(DrawRecord) / #sizeof(Vector4)
        let records = Swag.makeSlice(cast([*] const Vector4, cast(*const void, .records.storage())), count * PerRecord)
        try .dirty.write(device, ref .buffer, records, PerRecord)
        .revision = revision
        .cursor   = world.changeCursor()
    }

    // Destroys the table on `device`; the next upload writes every record again.
    mtd release(device: IDevice)
    {
        .buffer.release(device)
        .records.clear()
        .revision = 0
        .cursor   = {}
        .dirty.markAll()
    }

    // Updates the records of the slots in `changes`, and of the slots past the previous count.
    private mtd refreshChanged(world: *const RenderWorld)
    {
        let count    = world.slotCount()
        let uploaded = Math.min(.records.count, count)
        .records.resize(count)
        for slot in .changes where slot < uploaded
        {
            if .records[slot].refresh(world, slot, uploaded: true)
            {
                .dirty.mark(slot)
            }
        }

        for slot in uploaded until count
        {
            discard .records[slot].refresh(world, slot, uploaded: false)
            .dirty.mark(slot)
        }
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
    private func refreshRange(world: *const RenderWorld, draws: [..] DrawRecord, uploaded, first, end: u64)->DrawTableRange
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
