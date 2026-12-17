#global internal

using Core, Core.Math

// Where the draws of one page slot of the virtual shadow maps sit in the output of the culling of
// the slots ([[Renderer.planVirtualSlotDraws]]); empty when the slot does not draw through it.
struct VirtualSlotGate
{
    buffer:      BufferHandle     // The output of the culling: the indirect draws of the slots, then the instance pool.
    entry:       u32     // Its buffer table entry.
    keyBytes:    u64     // Byte of the arguments of the slot's first caster key,
    filterBytes: u64     // of its first light-filtering caster key,
    bucketBytes: u64     // of its first bucket culled on the GPU,
    countBytes:  u64     // and of the count of its first bucket of the cut.
}

impl VirtualSlotGate
{
    mtd const isValid()->bool => .buffer.isValid()

    // Returns the arguments of the caster keys of the slot from key `first` on.
    mtd const keys(first: u64)->DrawGate => .isValid() ? {.buffer, .keyBytes + first * DrawGate.ArgumentBytes, .entry} : {}

    // Returns the arguments of the light-filtering caster keys of the slot from key `first` on.
    mtd const filters(first: u64)->DrawGate => .isValid() ? {.buffer, .filterBytes + first * DrawGate.ArgumentBytes, .entry} : {}

    // Returns the arguments of the buckets of the slot's view culled on the GPU.
    mtd const buckets()->DrawGate => .isValid() ? {.buffer, .bucketBytes, .entry} : {}

    // Returns the counts of the buckets of the cut of the slot's view from bucket `first` on.
    mtd const counts(first: u64)->DrawGate => .isValid() ? {.buffer, .countBytes + first * #sizeof(u32), .entry} : {}
}

// The culling of the casters of each page slot of the virtual shadow maps on the GPU, against the
// page the slot received (std.prism.100).
//
// The casters of a page slot are those of its group's view, culled and cut at the level's texel
// for every page of the level the frame may ask for ([[ShadowMaps.addPageViews]]). The CPU does
// not know which page a slot gets, nor whether it gets one: the allocation fills the slots on the
// GPU. So every caster a slot draws goes through an indirect draw that the culling of the slots
// (`shaders/virtualpages.comp`, `VIRTUAL_CULL`) writes once the slots have their pages: a caster
// key of the CPU draws its instance only when the world box of its instance reaches the tile of
// the page, border included; a bucket of the view culled on the GPU ([[ShadowCulling]]) draws the
// instances of its list that reach it, from an instance pool; a bucket of the cut
// ([[GpuClusterCut]]) draws its clusters only in a slot with a page. An empty slot thus draws
// nothing, and a slot draws only the casters of its page.
//
// The table of a frame, which the CPU writes into upload memory once its passes are declared
// ([[Renderer.planVirtualSlotDraws]]), holds a header, the list offset of each bucket culled on
// the GPU, a record of each slot, then the template of each caster key of each group, its indexed
// arguments and the world box of its instance, and for each bucket of the cut of each group the
// word of its count in the cut buffer and its capacity. The output holds, per slot, the arguments
// of its caster keys, of its light-filtering caster keys and of the buckets of its view, then the
// counts of its buckets of the cut, then the instance pool. The pool starts at `InitialPool`
// instances and grows to what a frame kept; a frame whose slots need more leaves the pages of
// those slots to a later frame.
impl VirtualShadowMaps
{
    const InitialPool   = 4096_u32
    const CullHeader    = 16_u32     // Words of the header of the table.
    const CullSlotWords = 10_u32     // Words of the record of a slot in the table.
    const TemplateWords = 12_u32     // Words of a template: five of arguments, one unused, the center and half extents of a box.
    const NoView        = Swag.U32.Max

    // Creates the output of the culling of the slots for `words` words of draws and the instance
    // pool, again when it needs more.
    mtd prepareSlotDraws(device: IDevice, words: u64) fail
    {
        let needed = words + .slotPool
        if .slotDraws.isValid() and .slotDrawWords >= needed
        {
            return
        }

        var size = Math.max(.slotDrawWords, 4096)
        while size < needed
        {
            size *= 2
        }

        device.destroyDescriptor(.slotDrawsEntry)
        device.destroyBuffer(.slotDraws)
        .slotDraws      = {}
        .slotDrawsEntry = {}
        .slotDrawWords  = 0
        let bytes = size * #sizeof(u32)
        .slotDraws      = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .Indirect}, [])
        .slotDrawsEntry = try device.createBufferDescriptor(.slotDraws, 0, bytes)
        .slotDrawWords  = size
    }

    // Writes `words`, the table of the culling of the slots of the frame of frame slot `slot`, into
    // its upload buffer.
    mtd writeSlotTable(device: IDevice, slot: u32, words: [..] const u32) fail
    {
        let frame = ref .frames[slot]
        let bytes = Math.max(words.count, 1) * #sizeof(u32)
        if frame.tableBytes < bytes
        {
            device.destroyDescriptor(frame.tableEntry)
            device.destroyBuffer(frame.table)
            frame.table      = {}
            frame.tableEntry = {}
            frame.tableBytes = 0
            let size = Math.max(bytes, 16 * 1024)
            frame.table      = try device.createBuffer(BufferDesc{size: size, usage: .Storage, memory: .Upload}, [])
            frame.tableEntry = try device.createBufferDescriptor(frame.table, 0, size)
            frame.tableBytes = size
        }

        var mapped = try device.mapBuffer(frame.table)
        Memory.copy(mapped.buffer, words.buffer, words.count * #sizeof(u32))
        try device.flushBuffer(frame.table, 0, bytes)
    }

    // Grows the instance pool of the culling of the slots to `used` instances, what a frame kept.
    mtd growSlotPool(used: u32)
    {
        while .slotPool < used
        {
            .slotPool *= 2
        }
    }
}

// The culling of the casters of the page slots on the GPU.
impl Renderer
{
    // Writes the table of the culling of the page slots of the frame `d` draws, and gives each slot
    // the place of its draws in the output ([[VirtualShadowMaps.slotGates]]). See the culling of
    // the slots in [[VirtualShadowMaps]]. Returns the buffer table entries the culling reads: the
    // culled buffer of the shadow views, the culling records of the instance slots and the cut
    // buffer, zero for those the slots do not draw from.
    mtd planVirtualSlotDraws(d: *ViewDraw)->{culled: u32, boxes: u32, cut: u32} fail
    {
        let virtual = ref .shadows.virtual
        let culling = ref .viewState.shadowCulling
        let buckets = cast(u32, culling.buckets.count)
        var words   = ref virtual.slotTable
        words.clear()
        words.resize(cast(u64, VirtualShadowMaps.CullHeader + buckets + virtual.slots * VirtualShadowMaps.CullSlotWords))
        words.fill(0)
        for bucket, index in culling.buckets
        {
            words[VirtualShadowMaps.CullHeader + cast(u32, index)] = bucket.offset
        }

        // The templates of the caster keys of each group, then the counts of the cut.
        var templates: Array!{u32}
        var counts:    Array!{u32}
        var output = 0_u32
        var result:    {culled: u32, boxes: u32, cut: u32}
        virtual.slotGates.resize(cast(u64, virtual.slots))
        for group in virtual.groups
        {
            var keys:     [..] const u64 = []
            var filters:  [..] const u64 = []
            var clusters: [..] const ShadowClusterBucket = []
            var culled:   ShadowCulledDraws
            if group.view < d.shadowViews
            {
                let view = ref .shadows.views[group.view]
                keys     = view.keys.toSlice()
                filters  = view.filterKeys.toSlice()
                culled   = culling.drawsOf(group.view)
                clusters = .shadowClustersOf(group.view)
            }

            let keyFirst = cast(u32, templates.count / VirtualShadowMaps.TemplateWords)
            .addSlotTemplates(d.world, keys, ref templates)
            let filterFirst = cast(u32, templates.count / VirtualShadowMaps.TemplateWords)
            .addSlotTemplates(d.world, filters, ref templates)
            let countFirst = cast(u32, counts.count / 2)
            for bucket in clusters
            {
                counts.add(bucket.count)
                counts.add(bucket.capacity)
            }

            let culledOnGpu = culled.buckets.count != 0
            if culledOnGpu
            {
                result.culled = culled.entry
                result.boxes  = .drawTable().cullBuffer.descriptor.index
            }

            if clusters.count
            {
                result.cut = .gpuCulling.captured().entry
            }

            for slot in group.first until group.first + group.count
            {
                let at = cast(u64, VirtualShadowMaps.CullHeader + buckets + slot * VirtualShadowMaps.CullSlotWords)
                words[at]     = keyFirst
                words[at + 1] = cast(u32, keys.count)
                words[at + 2] = filterFirst
                words[at + 3] = cast(u32, filters.count)
                words[at + 4] = culledOnGpu ? culled.arguments : VirtualShadowMaps.NoView
                words[at + 5] = culled.position
                words[at + 6] = countFirst
                words[at + 7] = cast(u32, clusters.count)
                words[at + 8] = output
                let gate = ref virtual.slotGates[slot]
                gate.keyBytes    = cast(u64, output) * #sizeof(u32)
                gate.filterBytes = gate.keyBytes + keys.count * DrawGate.ArgumentBytes
                gate.bucketBytes = gate.filterBytes + filters.count * DrawGate.ArgumentBytes
                gate.countBytes  = gate.bucketBytes + buckets * DrawGate.ArgumentBytes
                output           += cast(u32, (keys.count + filters.count + buckets) * 5 + clusters.count)
            }
        }

        words[0] = virtual.slots
        words[1] = buckets
        words[2] = output
        words[3] = virtual.slotPool
        words[4] = cast(u32, words.count)
        words.add(templates.toSlice())
        words[5] = cast(u32, words.count)
        words.add(counts.toSlice())

        try virtual.prepareSlotDraws(.device, output)
        try virtual.writeSlotTable(.device, d.virtualSlot, words.toSlice())
        for ref gate in virtual.slotGates
        {
            gate.buffer = virtual.slotDraws
            gate.entry  = virtual.slotDrawsEntry.index
        }

        return result
    }

    // Appends to `templates` the template of each caster key of `keys`: the indexed arguments of
    // its draw, one instance, then the world box of its instance in `world`.
    private mtd addSlotTemplates(world: *const RenderWorld, keys: [..] const u64, templates: *Array!{u32})
    {
        for key in keys
        {
            let index = key & Renderer.DrawIndexMask
            let item  = .drawItems[index]
            let range = DrawRange.of(me, ref .primitives[item.primitive], .drawPipelines[index])
            let box   = item.instance < world.boxes.count ? world.boxes[item.instance] : WorldBox{{}, {-1, -1, -1}}
            templates.add(range.indexCount)
            templates.add(1)
            templates.add(range.firstIndex)
            templates.add(range.page)
            templates.add(0)
            templates.add(0)
            templates.add(LightGrid.bits(box.center.x))
            templates.add(LightGrid.bits(box.center.y))
            templates.add(LightGrid.bits(box.center.z))
            templates.add(LightGrid.bits(box.extent.x))
            templates.add(LightGrid.bits(box.extent.y))
            templates.add(LightGrid.bits(box.extent.z))
        }
    }
}
