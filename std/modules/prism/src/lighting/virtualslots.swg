#global internal

using Core, Core.Math

// Clip to the address space of the indirect lists even when the device
// does not report its heap size.
func shadowBinRoom(memory: DeviceMemory)->u64
    => Math.min(GpuClusterCut.gatedPoolLimit(memory), cast(u64, Swag.U32.Max / 2))

func shadowBinPages(room, peak: u64, limit: u32)->u32
    => peak ? cast(u32, Math.min(cast(u64, limit), Math.max(1_u64, room / peak))) : limit

// Records past which a table reserves an eighth more than it needs, and no longer twice as much.
const DoubledTableRecords = 65536_u64
const TableHeadroom       = 8_u64

// Returns the records to reserve for a table of `needed` records that now holds `reserved`, at
// least `minimum`. A small table doubles; a large one, of tens of megabytes, keeps a small margin.
func reservedTableRecords(reserved, needed, minimum: u64)->u64
{
    if needed > DoubledTableRecords
    {
        return needed + needed / TableHeadroom
    }

    var size = Math.max(reserved, minimum)
    while size < needed
    {
        size *= 2
    }

    return size
}

// Where the draws of one page slot of the virtual shadow maps sit in the output of the culling of
// the slots ([[Renderer.planVirtualSlotDraws]]); empty when the slot does not draw through it.
struct VirtualSlotGate
{
    binBase:     u32     // First word of compact draw lists in this slot, zero for the original draws.
    buffer:      BufferHandle     // The output of the culling: the indirect draws of the slots, then the instance pool.
    entry:       u32     // Its buffer table entry.
    keyBytes:    u64     // Byte of the arguments of the slot's first caster key,
    filterBytes: u64     // of its first light-filtering caster key,
    bucketBytes: u64     // of its first bucket culled on the GPU,
    countBytes:  u64     // of the count of its first bucket of the cut,
    movingBytes: u64     // and of its first caster key of a moving instance.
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
    mtd const counts(first: u64)->DrawGate => .isValid() ? {.buffer, .countBytes + first * DrawGate.ArgumentBytes, .entry} : {}

    // Returns the arguments of the caster keys of the moving instances of the slot from key `first` on.
    mtd const moving(first: u64)->DrawGate => .isValid() ? {.buffer, .movingBytes + first * DrawGate.ArgumentBytes, .entry} : {}
}

// The culling of the casters of each page slot of the virtual shadow maps on the GPU, against the
// page the slot received (std.prism.100).
//
// The casters of a page slot are those of its group's view, culled and cut at the level's texel
// for every page of the level the frame may ask for ([[ShadowMaps.addPageViews]]). The CPU does
// not know which page a slot gets, nor whether it gets one: the allocation fills the slots on the
// GPU. So every caster a slot draws goes through an indirect draw that the culling of the slots
// (`shaders/virtualpages.swg`, `VIRTUAL_CULL`) writes once the slots have their pages: a caster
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
// word of its count, its capacity and the first instance word in the cut buffer, followed by a flag for compact draws. The output holds, per slot, the arguments
// of its caster keys, of its light-filtering caster keys and of the buckets of its view, then the
// counts of its buckets of the cut, then the instance pool. The pool starts at `InitialPool`
// instances and grows to what a frame kept; a frame whose slots need more leaves the pages of
// those slots to a later frame.
impl VirtualShadowMaps
{
    const InitialPool   = 4096_u32
    const CullHeader    = cast(u32, #sizeof(Shading.SlotTable) / 4)
    const CullSlotWords = cast(u32, #sizeof(Shading.SlotCasters) / 4)
    const TemplateWords = cast(u32, #sizeof(Shading.CasterTemplate) / 4)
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

        let size = reservedTableRecords(.slotDrawWords, needed, 4096)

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
    mtd planVirtualSlotDraws(d: *ViewDraw)->struct {culled: u32, boxes: u32, cut: u32} fail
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
        var jobs:      Array!{u32}
        // Share the cut's device-scaled scratch limit across the full pages.
        // Large runs need filtering most, as the unbinned path draws the whole run.
        var room = shadowBinRoom(.deviceMemory)
        var fullPages = 0_u64
        for group in virtual.groups
        {
            fullPages += group.count
        }

        let perPage = room / Math.max(1_u64, fullPages)
        var lastView = NoLevel
        var position = 0_u32
        var demand = 0_u64
        for ref bucket in .gpuCulling.shadowBuckets
        {
            if bucket.view != lastView
            {
                position = 0
                demand = 0
                lastView = bucket.view
            }

            bucket.pageBin = NoLevel
            let indexed = bucket.meshPipeline == PipelineCache.Missing
            let canBin  = not indexed or (bucket.capacity > 1 and .drawTable().cullRecords.count == d.world.slotCount())
            let size = bucket.binWords()
            if not canBin
            {
                continue
            }

            demand += size
            virtual.binPeak = Math.max(virtual.binPeak, demand)
            if position + size <= perPage
            {
                bucket.pageBin = position
                position       += cast(u32, size)
            }
        }

        var output = 0_u32
        var result: struct {culled: u32, boxes: u32, cut: u32}
        virtual.slotGates.resize(cast(u64, virtual.slots))
        for group in virtual.groups
        {
            var keys:     [..] const u64 = []
            var filters:  [..] const u64 = []
            var moving:   [..] const u64 = []
            var clusters: [..] const ShadowClusterBucket = []
            var culled:   ShadowCulledDraws
            var places:   struct {keys, filters, moving: u32}
            if group.view < d.shadowViews
            {
                let view = ref .shadows.views[group.view]
                keys     = view.keys.toSlice()
                filters  = view.filterKeys.toSlice()
                moving   = view.dynamicKeys.toSlice()
                places   = {view.keySlots, view.filterSlots, view.dynamicSlots}
                culled   = culling.drawsOf(group.view)
                clusters = .shadowClustersOf(group.view)
            }

            let keyFirst = cast(u32, templates.count / VirtualShadowMaps.TemplateWords)
            .addSlotTemplates(d.world, keys, places.keys, ref templates)
            let filterFirst = cast(u32, templates.count / VirtualShadowMaps.TemplateWords)
            .addSlotTemplates(d.world, filters, places.filters, ref templates)
            let movingFirst = cast(u32, templates.count / VirtualShadowMaps.TemplateWords)
            .addSlotTemplates(d.world, moving, places.moving, ref templates)
            var binWords = 0_u32
            for bucket in clusters where bucket.pageBin != NoLevel
            {
                binWords = bucket.pageBin + cast(u32, bucket.binWords())
            }

            let needed = cast(u64, binWords) * group.count
            if not group.count or needed > room or jobs.count / 8 + clusters.count > 65000
            {
                binWords = 0
            }
            else
            {
                room -= needed
            }

            let countFirst = cast(u32, counts.count / 5)
            for bucket in clusters
            {
                counts.add(bucket.count)
                counts.add(bucket.capacity)
                counts.add(bucket.position)
                let bin = binWords and bucket.pageBin != NoLevel
                counts.add(bin ? 1_u32 : 0_u32)
                counts.add(bucket.meshPipeline == PipelineCache.Missing and (bucket.capacity == 1 or bucket.isInstanced()) ? bucket.arguments : NoLevel)
                if bin
                {
                    let job: [8] u32 = [group.first, group.count, bucket.count, bucket.capacity, bucket.position, bucket.arguments, bucket.meshPipeline == PipelineCache.Missing ? NoLevel : bucket.meshBuffers[0], bucket.pageBin]
                    jobs.add(job)
                }
            }

            let culledOnGpu = culled.buckets.count != 0
            if culledOnGpu
            {
                result.culled = culled.entry
                result.boxes  = .drawTable().cullBinding()
            }

            if clusters.count
            {
                result.cut = .gpuCulling.captured().entry
                if .drawTable().cullRecords.count == d.world.slotCount()
                {
                    result.boxes = .drawTable().cullBinding()
                }
            }

            // A moving slot draws the casters of the moving instances alone, over the static
            // depths of its page.
            for index in group.count + group.movingCount
            {
                let full = index < group.count
                let slot = full ? group.first + index : group.movingFirst + index - group.count
                let at   = cast(u64, VirtualShadowMaps.CullHeader + buckets + slot * VirtualShadowMaps.CullSlotWords)
                let gate = ref virtual.slotGates[slot]
                let base = (full ? keys.count + filters.count : 0) * 5
                words[at]        = keyFirst
                words[at + 1]    = full ? cast(u32, keys.count) : 0
                words[at + 2]    = filterFirst
                words[at + 3]    = full ? cast(u32, filters.count) : 0
                words[at + 4]    = full and culledOnGpu ? culled.arguments : VirtualShadowMaps.NoView
                words[at + 5]    = culled.position
                words[at + 6]    = countFirst
                words[at + 7]    = full ? cast(u32, clusters.count) : 0
                words[at + 8]    = output
                words[at + 9]    = movingFirst
                words[at + 10]   = cast(u32, moving.count)
                words[at + 11]   = output + cast(u32, base) + buckets * 5 + words[at + 7] * 5
                words[at + 12]   = group.first
                words[at + 13]   = group.count
                gate.keyBytes    = cast(u64, output) * #sizeof(u32)
                gate.filterBytes = gate.keyBytes + cast(u64, words[at + 1]) * DrawGate.ArgumentBytes
                gate.bucketBytes = gate.filterBytes + cast(u64, words[at + 3]) * DrawGate.ArgumentBytes
                gate.countBytes  = gate.bucketBytes + buckets * DrawGate.ArgumentBytes
                gate.movingBytes = cast(u64, words[at + 11]) * #sizeof(u32)
                output           = words[at + 11] + cast(u32, moving.count) * 5
                gate.binBase     = full and binWords ? output : 0
                words[at + 14]   = gate.binBase
                if full
                {
                    output += binWords
                }
            }
        }

        let total = words.count + templates.count + counts.count + jobs.count
        if words.capacity < total
        {
            words.reserve(total + total / TableHeadroom)
        }

        words[0] = virtual.slots
        words[1] = buckets
        words[2] = output
        words[3] = virtual.slotPool
        words[4] = cast(u32, words.count)
        words.add(templates.toSlice())
        words[5] = cast(u32, words.count)
        words.add(counts.toSlice())
        words[6] = cast(u32, words.count)
        words[7] = .drawTable().binding()
        words.add(jobs.toSlice())
        virtual.binJobs = cast(u32, jobs.count / 8)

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
    // its draw, one instance, then the world box of its instance in `world`. The first instance is
    // the position of the key in the frame's draw slot table, `slots` for the first key, where
    // [[recordDraws]] merges draws.
    private mtd addSlotTemplates(world: *const RenderWorld, keys: [..] const u64, slots: u32, templates: *Array!{u32})
    {
        let placed = .device.features().indirectCount
        for key, position in keys
        {
            let index = key & Renderer.DrawIndexMask
            let item  = .drawItems[index]
            let level = .casterDraws[index - .drawPipelines.count].level
            let range = DrawRange.of(me, ref .primitives[item.primitive], level)
            let box   = item.instance < world.boxes.count ? world.boxes[item.instance] : WorldBox{{}, {-1, -1, -1}}
            templates.add(range.indexCount)
            templates.add(1)
            templates.add(range.firstIndex)
            templates.add(range.page)
            templates.add(placed ? slots + cast(u32, position) : 0)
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
