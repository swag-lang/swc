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
    drawPages: RecordPages                       // Descriptors of the draw records when paged.
    records:  Array!{Shading.DrawConstants}     // Staging of `buffer`, as last uploaded, kept between frames; empty once a still world is uploaded.
    revision: u64                               // Transform revision mirrored by the table.
    cursor:   ChangeCursor                      // Change log of the world the table mirrors, read up to here.
    changes:     Array!{u32}                    // Slots the world changed since `cursor`.
    changeMasks: Array!{u64}                     // Retained slots already seen when compacting `changes`.
    dirty:    DirtyRecords                      // Records of `records` to write to `buffer`.
    ranges:   Array!{DrawTableRange}            // Changed records reported by each update job.

    // What the instance culling pass reads.
    cullBuffer:     ElementArray           // Each instance's `CullRecord`.
    cullPages:      RecordPages            // Descriptors of the culling records when paged.
    cullRecords:    Array!{CullRecord}     // Staging of `cullBuffer`, as last uploaded.
    cullDirty:      DirtyRecords           // Records of `cullRecords` to write to `cullBuffer`.
    tree:           InstanceTree           // The hierarchy of boxes over the slots of `cullRecords`.
    treeBuild:      maybe *InstanceTreeBuild
    treeDeferred:   bool                   // Full hierarchy for the current records is pending.
    treePrefix:     u64                    // Unchanged prefix covered by the tree while a build is deferred.
    cullRevision:   u64                    // Changes when the CPU culling records change.
    meshCounts:     Array!{u32}            // Live slots that place each mesh undeformed, at `mesh * 2`, plus one when mirrored.
    primitiveBoxes: ElementArray           // Local box of each primitive, center then half extents.
    meshPrimitives: ElementArray           // First primitive of each mesh, then the primitive count, as words.
    catalogOrigin:  u64                    // Change log that names the uploaded bounds.
    catalogMeshes:  u64                    // Meshes included in that upload.
    catalogStale:   bool                   // Whether the two arrays above must be written again.
    cullCurrent:    bool                   // Whether the three arrays above hold the culling of `records`.
    cullMirror:     bool                   // Whether the CPU culling records follow the world.
}

// Descriptors of aligned subranges of one record buffer. The directory begins
// with the page shift and one vector later lists the descriptors.
struct RecordPages
{
    directory: ElementArray
    entries:   Array!{Descriptor}
    active:    bool
}

impl RecordPages
{
    mtd const binding(buffer: *const ElementArray)->u32
        => .active ? .directory.descriptor.index | Shading.PagedDrawRecords : buffer.descriptor.index

    mtd release(device: IDevice)
    {
        for entry in .entries
        {
            device.destroyDescriptor(entry)
        }

        .entries.clear()
        .directory.release(device)
        .active = false
    }
}

// First changed draw record and one past the last, zero when nothing changed.
private struct DrawTableRange
{
    first, end: u64
}

// Owns a frozen set of culling records and the CPU hierarchy until the renderer takes it.
internal struct InstanceTreeBuild
{
    work:         Swag.Work
    records:      Array!{CullRecord}
    tree:         InstanceTree
    cursor:       ChangeCursor
    cullRevision: u64
    abandoned:    bool
}

impl DrawTable
{
    const DrawHeadroom = 4 * 1024 * 1024_u64 / #sizeof(Vector4)
    const CullHeadroom = 1024 * 1024_u64 / #sizeof(Vector4)
    const CopyPrefixMin = 1024 * 1024_u64 / #sizeof(Vector4)
    const DrawElements = #sizeof(Shading.DrawConstants) / #sizeof(Vector4)
    const CullElements = #sizeof(CullRecord) / #sizeof(Vector4)
    const DrawMirrorHeadroom = 16 * 1024 * 1024_u64 / #sizeof(Shading.DrawConstants)
    const CullMirrorHeadroom = 4 * 1024 * 1024_u64 / #sizeof(CullRecord)
    const BackgroundTreeSlots = 32768_u64
    const DenseCullChanges = 4096_u64
    const TreeCatchUpSlots = 1024_u64
    const OrderChangesMinSlots = 128 * 1024_u64
    const OrderChangesMinEntries = 8 * 1024_u64
    const StillChunkSlots = 64 * 1024_u64

    // Writes the records of the instance slots whose transforms or deformation ranges changed.
    // The world's change log names those slots. Without a usable cursor, compare every slot.
    //
    // With `culling`, also writes what the instance culling pass reads. `clusters` retains
    // its CPU mirror when a cluster cut needs it without instance culling. Otherwise that
    // copy is released and written whole when a later frame needs it again.
    mtd upload(device: IDevice, world: *const RenderWorld, culling = false, profiler: maybe *FrameProfiler = null, parent: ProfileJob = {}, clusters = false) fail
    {
        let count    = world.slotCount()
        let revision = world.placementRevision
        let mirror   = culling or clusters
        if not count
        {
            .releaseEmpty(device)
            return
        }

        // A failed GPU write invalidates the snapshot used to detect changes on the next frame.
        defer #fail
        {
            .records.clear()
            .revision = 0
            .cursor   = {}
            .dirty.markAll()
            .abandonTreeBuild()
        }

        let range = device.features().maxStorageBufferBytes
        let drawPages = requiresPages(count, range)
        let cullPages = culling and requiresPages(count, range, #sizeof(CullRecord))
        if revision and revision == .revision and culling == .cullCurrent and mirror == .cullMirror and
           drawPages == .drawPages.active and cullPages == .cullPages.active
        {
            if culling
            {
                try .writeCatalog(device, world)
            }

            if culling and .treeDeferred
            {
                try .uploadHierarchy(device, world, profiler, parent, dense: false)
            }
            else
            {
                .abandonTreeBuild()
            }

            return
        }

        // The records of a still world stay as uploaded, whatever else must be written again.
        let written = world.still and revision and revision == .revision and drawPages == .drawPages.active
        let previousCullCount = .cullRecords.count
        // The first records of a still world go up in chunks: no mirror of them is kept, so none
        // needs to hold them all at once.
        let chunked = not written and world.still and .records.isEmpty() and not drawPages and
                      not .drawPages.directory.descriptor.isValid()
        if chunked
        {
            let writing = profiler?.beginJob("write draw records", parent) orelse ProfileJob{}
            defer profiler?.endJob(writing)
            try .writeStillRecords(device, world, mirror)
        }

        if not chunked
        {
            let preparing = profiler?.beginJob("prepare draw records", parent) orelse ProfileJob{}
            defer profiler?.endJob(preparing)
            .changes.clear()
            if written
            {
                if mirror
                {
                    .refreshAllCulls(world)
                }
            }
            else if .records.count and world.changedSlots(.cursor, ref .changes)
            {
                .refreshChanged(world, mirror)
            }
            else
            {
                // A dense table's first growth otherwise copies both old CPU mirrors before
                // writing any new records. Reserve bounded space when those mirrors are empty.
                if .records.isEmpty() and count >= BackgroundTreeSlots
                {
                    .records.reserve(world.still ? count : count + Math.min(count, DrawMirrorHeadroom))
                    if mirror
                    {
                        .cullRecords.reserve(world.still ? count : count + Math.min(count, CullMirrorHeadroom))
                    }
                }

                .refreshAll(world, mirror)
            }
        }

        if not written and not chunked
        {
            let writing = profiler?.beginJob("write draw records", parent) orelse ProfileJob{}
            defer profiler?.endJob(writing)
            let records = Swag.makeSlice(cast([*] const Vector4, cast(*const void, .records.storage())), count * DrawElements)
            try writeRecordStorage(device, ref .buffer, ref .drawPages, ref .dirty, records, DrawElements, DrawHeadroom)
            if world.still
            {
                .records.free()
            }
        }

        if culling
        {
            if not .cullDirty.isClean() or count != previousCullCount
            {
                .cullRevision += 1
            }

            let dense = .cullDirty.whole or .cullDirty.indices.count >= DenseCullChanges or previousCullCount >= count + DenseCullChanges
            try .uploadHierarchy(device, world, profiler, parent, dense)
            let writing = profiler?.beginJob("write cull records", parent) orelse ProfileJob{}
            defer profiler?.endJob(writing)
            let culls = Swag.makeSlice(cast([*] const Vector4, cast(*const void, .cullRecords.storage())), count * CullElements)
            try writeRecordStorage(device, ref .cullBuffer, ref .cullPages, ref .cullDirty, culls, CullElements, CullHeadroom)
            try .writeCatalog(device, world)
        }
        else
        {
            .releaseCulling(device)
        }

        if not mirror
        {
            .releaseCullMirror()
        }

        .cullCurrent = culling
        .cullMirror  = mirror

        .revision = revision
        .cursor   = world.changeCursor()
    }

    func requiresPages(slots, range: u64, recordBytes: u64 = #sizeof(Shading.DrawConstants))->bool
        => range != 0 and slots > range / recordBytes

    mtd const binding()->u32 => .drawPages.binding(ref .buffer)

    mtd const cullBinding()->u32 => .cullPages.binding(ref .cullBuffer)

    private func writeRecordStorage(device: IDevice, buffer: *ElementArray, pages: *RecordPages, dirty: *DirtyRecords, records: [..] const Vector4, stride, headroom: u64) fail
    {
        let range = device.features().maxStorageBufferBytes
        let paged = requiresPages(records.count / stride, range, stride * #sizeof(Vector4))
        if not paged
        {
            if pages.directory.descriptor.isValid() and records.count <= buffer.count and not buffer.descriptor.isValid()
            {
                let bytes = buffer.count * #sizeof(Vector4)
                buffer.descriptor = try device.createBufferDescriptor(buffer.buffer, 0, range ? Math.min(range, bytes) : bytes)
            }

            let grew = records.count > buffer.count
            try writeRecords(device, buffer, dirty, records, stride, headroom)
            if grew and pages.directory.descriptor.isValid()
            {
                pages.release(device)
            }

            pages.active = false
            return
        }

        if pages.directory.descriptor.isValid() and records.count <= buffer.count
        {
            try dirty.write(device, buffer, records, stride)
            pages.active = true
            return
        }

        // A power-of-two count keeps indexing cheap. Every page starts at a
        // 256-byte boundary, the maximum Vulkan storage offset alignment.
        let recordBytes = stride * #sizeof(Vector4)
        let slots       = range / recordBytes
        var pageSlots   = 1_u64
        var shift       = 0_u32
        while pageSlots * recordBytes % 256 != 0
        {
            pageSlots *= 2
            shift     += 1
        }

        if slots < pageSlots
        {
            fail Errors.OverflowError{"the storage buffer range is too short for aligned record pages"}
        }

        while pageSlots <= slots / 2
        {
            pageSlots *= 2
            shift     += 1
        }

        let capacity = records.count + Math.min(headroom, records.count / 4)
        var kept     = 0_u64
        var copyDevice: maybe *VulkanDevice
        if device is VulkanDevice as vulkan
        {
            kept = copyPrefix(buffer, dirty, stride)
            if kept >= CopyPrefixMin
            {
                copyDevice = vulkan
            }
        }

        var bytes: [..] const u8 = []
        if not copyDevice
        {
            bytes = Swag.makeSlice(cast([*] const u8, records.buffer), records.count * #sizeof(Vector4))
        }

        var replacement: ElementArray
        var directory: ElementArray
        var descriptors: Array!{Descriptor}
        defer #fail
        {
            for descriptor in descriptors
            {
                device.destroyDescriptor(descriptor)
            }

            directory.release(device)
            replacement.release(device)
        }

        let storage = try ElementArray.allocate(device, capacity, bytes, minimumCapacity: records.count)
        replacement.buffer = storage.buffer
        replacement.count  = storage.capacity
        let pageElements = pageSlots * stride
        let pageCount    = (storage.capacity + pageElements - 1) / pageElements
        var entries: Array!{Vector4}
        entries.resize(1 + (pageCount + 3) / 4)
        let words = cast([*] u32, unwrap entries.buffer)
        words[0] = shift
        for page in pageCount
        {
            let first = page * pageElements
            let count = Math.min(storage.capacity - first, pageElements)
            let descriptor = try device.createBufferDescriptor(replacement.buffer, first * #sizeof(Vector4), count * #sizeof(Vector4))
            descriptors.add(descriptor)
            words[4 + page] = descriptor.index
        }

        try directory.write(device, entries.toSlice())
        if copyDevice
        {
            try replacement.writeAfterCopy(copyDevice, buffer.buffer, records, kept)
        }

        pages.release(device)
        buffer.release(device)
        deref buffer    = replacement
        pages.directory = directory
        pages.entries   = #move descriptors
        pages.active    = true
        dirty.whole     = false
        dirty.indices.clear()
    }

    private func copyPrefix(buffer: *const ElementArray, dirty: *const DirtyRecords, stride: u64)->u64
    {
        if dirty.whole or buffer.count < CopyPrefixMin
        {
            return 0
        }

        // The first new record is marked too, so unwritten headroom never gets copied.
        var kept = buffer.count / stride
        for index in dirty.indices
        {
            kept = Math.min(kept, cast(u64, index))
        }

        return kept * stride
    }

    // A replacement can take an unchanged prefix from the previous buffer. The upload queue
    // carries that copy and the staged suffix before the new descriptor is read.
    private func writeRecords(device: IDevice, buffer: *ElementArray, dirty: *DirtyRecords, records: [..] const Vector4, stride, headroom: u64) fail
    {
        if device is VulkanDevice as vulkan where records.count > buffer.count
        {
            let kept = copyPrefix(buffer, dirty, stride)
            if kept >= CopyPrefixMin
            {
                let capacity = records.count + Math.min(headroom, records.count / 4)
                var replacement = ElementArray{concurrentRead: buffer.concurrentRead}
                defer #fail replacement.release(device)
                try replacement.replace(device, capacity, [], minimumCapacity: records.count)
                try replacement.writeAfterCopy(vulkan, buffer.buffer, records, kept)
                buffer.publishSnapshot(device, ref replacement)
                dirty.indices.clear()
                return
            }
        }

        try dirty.write(device, buffer, records, stride, headroom)
    }

    // Releases the storage of an empty world without waiting for a background tree build.
    private mtd releaseEmpty(device: IDevice)
    {
        .abandonTreeBuild()
        if .buffer.buffer.isValid() or .cullBuffer.buffer.isValid() or .records.capacity or .cullRecords.capacity
        {
            .drawPages.release(device)
            .buffer.release(device)
            .releaseCulling(device)
            .drawPages.entries.free()
            .cullPages.entries.free()
            .records.free()
            .releaseCullMirror()
            .changes.free()
            .changeMasks.free()
            .ranges.free()
            .dirty.indices.free()
            .dirty.runs.free()
            .revision = 0
            .cursor = {}
            .dirty.markAll()
        }
    }

    // Frees the CPU culling copy when no view can use it.
    private mtd releaseCullMirror()
    {
        .cullRecords.free()
        .meshCounts.free()
        .cullDirty.indices.free()
        .cullDirty.runs.free()
        .tree.elements.free()
        .tree.leafOf.free()
        .tree.parents.free()
        .tree.dirty.indices.free()
        .tree.dirty.runs.free()
        .cullMirror = false
    }

    // Destroys the table on `device`; the next upload writes every record again.
    mtd release(device: IDevice)
    {
        if let job = .treeBuild
        {
            job.work.wait()
            Memory.delete(job)
            .treeBuild = null
        }

        .drawPages.release(device)
        .buffer.release(device)
        .releaseCulling(device)
        .records.clear()
        .cullRecords.clear()
        .meshCounts.clear()
        .cullMirror = false
        .revision = 0
        .cursor   = {}
        .dirty.markAll()
    }

    // Releases the GPU copy of what the instance culling pass reads, to be written whole again.
    private mtd releaseCulling(device: IDevice)
    {
        .abandonTreeBuild()
        .treeDeferred = false
        .treePrefix   = 0
        .cullPages.release(device)
        .cullBuffer.release(device)
        .tree.release(device)
        .primitiveBoxes.release(device)
        .meshPrimitives.release(device)
        .cullDirty.markAll()
        .catalogStale = true
        .cullCurrent  = false
    }

    // Reports whether the published tree covers at least the unchanged prefix of the current records.
    mtd const hasHierarchy()->bool => (not .treeDeferred or .treePrefix != 0) and .tree.buffer.buffer.isValid()

    // First slot outside the tree, when the pass uses it.
    mtd const firstFlatSlot()->u64 => .treeDeferred ? .treePrefix : .cullRecords.count

    private mtd abandonTreeBuild()
    {
        if let job = .treeBuild
        {
            job.abandoned = true
            if job.work.isDone()
            {
                Memory.delete(job)
                .treeBuild = null
            }
        }
    }

    private mtd uploadHierarchy(device: IDevice, world: *const RenderWorld, profiler: maybe *FrameProfiler, parent: ProfileJob, dense: bool) fail
    {
        let building = profiler?.beginJob("draw table hierarchy", parent) orelse ProfileJob{}
        defer profiler?.endJob(building)
        let records = .cullRecords.toSlice()
        if records.count < BackgroundTreeSlots
        {
            .abandonTreeBuild()
            if .treeDeferred
            {
                .tree.build(records)
            }
            else
            {
                .tree.update(records, ref .cullDirty)
            }

            .treeDeferred = false
            try .tree.write(device)
            return
        }

        if let job = .treeBuild where job.work.isDone()
        {
            .treeBuild = null
            defer Memory.delete(job)
            if not job.abandoned and .acceptTreeBuild(job, world, records)
            {
                let buffer = .tree.buffer
                .tree = #move job.tree
                .tree.buffer = buffer
                .treeDeferred = false
                let publishing = profiler?.beginJob("publish draw hierarchy", building) orelse ProfileJob{}
                defer profiler?.endJob(publishing)
                try .tree.write(device)
                return
            }
        }

        if not .treeDeferred and not dense and .tree.tryRefit(records, ref .cullDirty)
        {
            try .tree.write(device)
            return
        }

        // A dense edit to a published tree is likely to be followed by more changes. Wait for
        // a quieter update before copying the records. The first tree can start immediately.
        let first = not .treeDeferred and not .tree.nodeCount
        if not .treeBuild and (first or not dense)
        {
            let job = Memory.new!{InstanceTreeBuild}()
            job.records.add(records)
            job.cursor = world.changeCursor()
            job.cullRevision = .cullRevision
            job.tree.generation = .tree.generation
            .treeBuild = job
            job.work.submit(func|job|() { job.tree.build(job.records.toSlice(), parallelOrder: false) }, .Background)
        }

        .keepTreePrefix(records.count)
        .treeDeferred = true
    }

    // While only appending or editing the new slots, the old tree can still reject its whole
    // subtrees. An edit within its prefix makes the pass fall back to scanning every slot.
    private mtd keepTreePrefix(slots: u64)
    {
        if not .treeDeferred
        {
            .treePrefix = .tree.leafOf.count
        }

        if not .treePrefix or .cullDirty.whole or slots < .treePrefix
        {
            .treePrefix = 0
            return
        }

        for slot in .cullDirty.indices where slot < .treePrefix
        {
            .treePrefix = 0
            return
        }
    }

    // An unchanged result can be used as it is. Small movements can follow the existing
    // refit path. A changed membership or an unavailable log needs a new build.
    private mtd const acceptTreeBuild(job: *InstanceTreeBuild, world: *const RenderWorld, records: [..] const CullRecord)->bool
    {
        if job.cullRevision == .cullRevision
        {
            return true
        }

        let cursor = world.changeCursor()
        if cursor.origin != job.cursor.origin or cursor.serial <= job.cursor.serial or cursor.serial - job.cursor.serial > TreeCatchUpSlots
        {
            return false
        }

        var changed: Array!{u32}
        if not world.changedSlots(job.cursor, ref changed)
        {
            return false
        }

        var dirty: DirtyRecords
        for slot in changed where slot < records.count
        {
            dirty.mark(slot)
        }

        return job.tree.tryRefit(records, ref dirty)
    }

    // Both CPU mirrors read the current world. Compact their local copy of a repeated log,
    // and visit a large scattered set in slot order for locality.
    private mtd compactChanges(kept: u64)
    {
        let words = (kept + 63) / 64
        let dense = .changes.count >= Math.max(512, words * 8)
        // Bound bitmap work by the size of the log even in a very sparse world.
        let order = kept >= OrderChangesMinSlots and .changes.count >= Math.max(OrderChangesMinEntries, words) and
                    not Slice.isSorted(.changes.toSlice())
        if not dense and not order
        {
            return
        }

        .changeMasks.resize(words)
        Slice.fill(.changeMasks.toSlice(), 0_u64)
        if order
        {
            .compactInSlotOrder(kept)
            return
        }

        var unique: u64
        for slot in .changes where slot < kept
        {
            let word = ref .changeMasks[slot >> 6]
            let mask = 1_u64 << (slot & 63)
            if deref word & mask
            {
                continue
            }

            deref word |= mask
            .changes[unique] = slot
            unique += 1
        }

        .changes.truncate(unique)
    }

    // Collects retained slots in ascending order into the local copy.
    private mtd compactInSlotOrder(kept: u64)
    {
        for slot in .changes where slot < kept
        {
            .changeMasks[slot >> 6] |= 1_u64 << (slot & 63)
        }

        var unique: u64
        for mask, index in .changeMasks where mask
        {
            var bits = mask
            while bits
            {
                .changes[unique] = cast(u32, index * 64 + Math.trailingZeros(bits))
                unique += 1
                bits &= bits - 1
            }
        }

        .changes.truncate(unique)
    }

    // Updates the records of the slots in `changes`, and of the slots past the previous count.
    private mtd refreshChanged(world: *const RenderWorld, mirror: bool)
    {
        let count    = world.slotCount()
        let uploaded = Math.min(.records.count, count)
        let culled   = Math.min(.cullRecords.count, count)
        .compactChanges(Math.max(uploaded, culled))
        .records.resizeUninitialized(count)
        for slot in .changes where slot < uploaded
        {
            if .records[slot].refresh(world, slot, uploaded: true)
            {
                .dirty.mark(slot)
            }
        }

        const Block = 512_u64
        if count - uploaded >= Block * 16 and Swag.workerCount() > 1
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

        if not mirror
        {
            return
        }

        // The slots dropped from the end of the world no longer count for their mesh.
        for slot in count until .cullRecords.count
        {
            .countSlot(.cullRecords[slot], -1)
        }

        .cullRecords.resizeUninitialized(count)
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

    // Rewrites the culling record of every slot and the counts of every mesh.
    private mtd refreshAllCulls(world: *const RenderWorld)
    {
        let count = world.slotCount()
        .cullRecords.resizeUninitialized(count)
        .meshCounts.clear()
        .meshCounts.resize(world.meshBoxes.count * 2)
        for slot in count
        {
            .cullRecords[slot] = CullRecord.of(world, slot)
            .countSlot(.cullRecords[slot], 1)
        }

        .cullDirty.markAll()
    }

    // Uploads the new bounds and offsets after an append. A new log can also contain
    // replacements of existing bounds, so it requires a complete upload.
    private mtd writeCatalog(device: IDevice, world: *const RenderWorld) fail
    {
        let meshes = world.meshBoxes.count
        let sameCatalog = not .catalogStale and .catalogOrigin == world.changeOrigin
        if sameCatalog and .catalogMeshes == meshes
        {
            return
        }

        defer #fail .catalogStale = true
        var firstBox, firstWord: u64
        if sameCatalog and .catalogMeshes < meshes
        {
            firstBox  = world.meshFirst[.catalogMeshes]
            // Start at the first padded word of the old array, rounded down to an element.
            firstWord = (.catalogMeshes + 1) & ~3_u64
        }

        if not (device is VulkanDevice)
        {
            if world.primitiveBoxes.count * 2 > .primitiveBoxes.count
            {
                firstBox = 0
            }

            if (world.meshFirst.count + 3) / 4 > .meshPrimitives.count
            {
                firstWord = 0
            }
        }

        var boxes: Array!{Vector4}
        boxes.reserve((world.primitiveBoxes.count - firstBox) * 2)
        for box in world.primitiveBoxes.toSlice()[firstBox until world.primitiveBoxes.count]
        {
            boxes.add({box.center.x, box.center.y, box.center.z, 0})
            boxes.add({box.extent.x, box.extent.y, box.extent.z, 0})
        }

        // Four words to an element, the last one padded.
        var words: Array!{u32}
        words.add(world.meshFirst.toSlice()[firstWord until world.meshFirst.count])
        while words.count % 4
        {
            words.add(0)
        }

        let offsets = Swag.makeSlice(cast([*] const Vector4, cast(*const void, words.storage())), words.count / 4)
        try writeCatalogRange(device, ref .primitiveBoxes, firstBox * 2, boxes.toSlice())
        try writeCatalogRange(device, ref .meshPrimitives, firstWord / 4, offsets)
        .meshCounts.resize(meshes * 2)
        .catalogOrigin = world.changeOrigin
        .catalogMeshes = meshes
        .catalogStale  = false
    }

    // Keeps the uploaded prefix on Vulkan even when the new bounds need a larger buffer.
    private func writeCatalogRange(device: IDevice, buffer: *ElementArray, first: u64, elements: [..] const Vector4) fail
    {
        if elements.count == 0
        {
            return
        }

        let total = first + elements.count
        if total <= buffer.count
        {
            try buffer.writeAt(device, first, elements)
        }
        else if device is VulkanDevice as vulkan where first
        {
            let capacity = total + Math.min(ElementArray.SnapshotHeadroom, total / 4)
            var replacement = ElementArray{concurrentRead: buffer.concurrentRead}
            defer #fail replacement.release(device)
            try replacement.replace(device, capacity, [], minimumCapacity: total)
            try vulkan.copyUploadBufferPrefix(buffer.buffer, replacement.buffer, first * #sizeof(Vector4))
            try replacement.writeAt(device, first, elements)
            buffer.publishSnapshot(device, ref replacement)
        }
        else
        {
            Swag.assert(first == 0)
            try buffer.write(device, elements, ElementArray.SnapshotHeadroom)
        }
    }

    // Compares every slot with its record, and marks the changed ones as one range from the first
    // to the last.
    private mtd refreshAll(world: *const RenderWorld, mirror: bool)
    {
        // Records past the previous count are new.
        let count    = world.slotCount()
        let uploaded = .records.count
        .records.resizeUninitialized(count)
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

        if mirror
        {
            .refreshAllCulls(world)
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

    // Writes every record of a still world, `StillChunkSlots` at a time, then releases the
    // staging: the records of a large world are never all held at once.
    private mtd writeStillRecords(device: IDevice, world: *const RenderWorld, mirror: bool) fail
    {
        let count    = world.slotCount()
        let elements = count * DrawElements
        if elements > .buffer.count
        {
            try .buffer.replace(device, elements + Math.min(DrawHeadroom, elements / 4), [], minimumCapacity: elements)
        }

        .records.resizeUninitialized(Math.min(count, StillChunkSlots))
        var first = 0_u64
        while first < count
        {
            let size  = Math.min(StillChunkSlots, count - first)
            let draws = .records.toSlice()[0 until size]
            const BatchSize = 8192_u64
            parallel for |world, draws, first, size| batch in (size + BatchSize - 1) / BatchSize
            {
                let start = batch * BatchSize
                for index in start until Math.min(start + BatchSize, size)
                {
                    discard draws[index].refresh(world, first + index, uploaded: false)
                }
            }

            let written = Swag.makeSlice(cast([*] const Vector4, cast(*const void, draws.buffer)), size * DrawElements)
            try .buffer.writeAt(device, first * DrawElements, written)
            first += size
        }

        .records.free()
        .drawPages.active = false
        .dirty.indices.clear()
        .dirty.whole = false
        if mirror
        {
            .refreshAllCulls(world)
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
