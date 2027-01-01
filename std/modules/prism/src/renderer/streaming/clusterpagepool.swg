#global internal

using Core, Core.Math

// A run of elements of a buffer of the page pool.
struct PoolRun
{
    first: u32
    count: u32
}

// Hands out runs of a fixed number of elements, the first free run that fits; freed runs merge
// with their neighbours. Every run starts at a multiple of `unit`.
struct RunAllocator
{
    free: Array!{PoolRun}     // Free runs in increasing order, never adjacent.
    unit: u32 = 1
}

impl RunAllocator
{
    const NoRun = Swag.U32.Max

    func create(capacity: u32, unit = 1_u32)->RunAllocator
    {
        var result = RunAllocator{unit: unit}
        result.free.add({0, capacity})
        return result
    }

    // Returns a run that holds `count` elements, which starts at `NoRun` when none is free. It takes
    // whole units, or what is left of the last one.
    mtd allocate(count: u32)->PoolRun
    {
        for ref run, index in .free where run.count >= count
        {
            let over   = count % .unit
            let result = PoolRun{run.first, over ? Math.min(run.count, count + .unit - over) : count}
            run.first += result.count
            run.count -= result.count
            if not run.count
            {
                .free.removeAtOrdered(index)
            }

            return result
        }

        return {NoRun, 0}
    }

    // Gives back a run that `allocate` handed out.
    mtd release(run: PoolRun)
        where ends .free
    {
        if not run.count
        {
            return
        }

        var at = 0_u64
        while at < .free.count and .free[at].first < run.first
        {
            at += 1
        }

        .free.insertAt(at, run)
        if at + 1 < .free.count and .free[at].first + .free[at].count == .free[at + 1].first
        {
            .free[at].count += .free[at + 1].count
            .free.removeAtOrdered(at + 1)
        }

        if at > 0 and .free[at - 1].first + .free[at - 1].count == .free[at].first
        {
            .free[at - 1].count += .free[at].count
            .free.removeAtOrdered(at)
        }
    }

    // Reports whether every element is free.
    mtd const isEmpty(capacity: u32)->bool => .free.count == 1 and .free[0].first == 0 and .free[0].count == capacity
}

// One buffer of the page pool: the words of the pages placed in it.
struct ClusterPageChunk
{
    words:   BufferHandle
    storage: Descriptor     // Its storage entry, through which the shaders read it.
    runs:    RunAllocator
    pages:   u32     // Pages placed in it.
    bytes:   u64     // Buffer allocation, including guard words and backend padding.
}

// Where the pool placed one page: the run of words it takes in its chunk, up to the next page.
struct ClusterPagePlace
{
    chunk: u32 = ClusterPagePool.NoChunk
    words: PoolRun
    bytes: u64     // Bytes of the page.
}

impl ClusterPagePlace
{
    // Returns the corner address of the first corner of the page ([[Shading.cornerAddressOf]]). An indexed draw of the page takes it as its vertex offset
    // over the indices of the page, so that each vertex of the draw names its page and its place
    // there (`shaders/clusterpage.swg`).
    mtd const corner()->u32 => Shading.cornerAddressOf(.words.first)

    // Returns the first index of the page, among the 16-bit indices of its chunk.
    mtd const firstIndex()->u32 => (.words.first + ClusterPage.HeadWords) * 2

    // Returns the byte offset where a producer writes the page in its chunk buffer.
    mtd const byteOffset()->u64 => cast(u64, .words.first) * 4
}

struct RetiredClusterChunk
{
    buffer: BufferHandle
    bytes:  u64
}

// The packed pages of the cluster hierarchies of a renderer (std.prism.012, std.prism.099), as
// the pack stores them ([[ClusterPage]]), in a few large storage buffers instead of one set per
// page, so that the clusters of every page of one primitive draw from one indirect draw per chunk
// ([[GpuClusterCut]]). Every path reads the pages themselves: the vertex stage of an indexed draw,
// the mesh stage, the software rasterization and the resolve of the visibility buffer decode the
// vertices they need. An indexed draw of a cluster binds its chunk as its index buffer: every
// page is stored there with 16-bit indices ([[ClusterPage.widened]]), so that the vertices its
// triangles share are shaded once, and its vertex offset, the corner address of its page, gives
// each vertex of the draw its page.
//
// A page goes to the first chunk with room for its words, or to a new chunk; a chunk is released
// with its last page. A new chunk takes as much as all the live ones: every list of draws is split by
// chunk, in every view, so their number must not follow the size of the scene. A write reaches the chunk after the work already submitted, which may still
// read the page that occupied the run before.
struct ClusterPagePool
{
    chunks:         Array!{ClusterPageChunk}
    payloadBytes:   u64     // Placed pages, including pending transfers.
    committedBytes: u64     // Allocations of the live chunk buffers.
    retired:        Array!{RetiredClusterChunk}
    retiringBytes:  u64     // Released buffers that the device still holds for submitted work.
}

impl ClusterPagePool
{
    const NoChunk = Swag.U32.Max

    // The file of the shaders that read the pages.
    const SwagFile = #run swagFile("clusterpage.swg", #include("../shaders/clusterpage.swg"))

    // Words of the pages of the smallest chunk, when memory allows it, then bits of the corner of a
    // page in a corner address, and words that the 31 bits of a vertex offset can reach.
    const ChunkWords = 1_u32 << 21
    const SpareWords = 4_u32     // After the pages: the last fields of the last one are read with the words that follow.
    const CornerBits = Shading.ClusterPageCornerBits
    const PageUnit   = 1_u32 << Shading.ClusterPageUnitBits
    const ReachWords = 1_u64 << (31 - CornerBits + Shading.ClusterPageUnitBits)

    #assert(ClusterPage.MaxVertices <= (1_u64 << CornerBits))
    #assert(MeshPageCook.ClusterTriangles * 3 <= (1_u64 << CornerBits))

    // A nonempty pool needs space for at least one set of guard words beside the pages.
    func payloadLimit(bytes: u64)->u64 => bytes - Math.min(bytes, cast(u64, SpareWords) * 4)

    // Reserves one page's final bytes and accounts for its run before a producer writes it.
    // Returns NoChunk when a new buffer would exceed `room` bytes of additional commitment.
    mtd reserve(device: IDevice, bytes: u64, room = Swag.U64.Max)->ClusterPagePlace fail
    {
        if not bytes or bytes % 4 or bytes > cast(u64, ChunkWords) * 4
        {
            fail Errors.BadParameterError{"a cluster reservation needs a word-aligned page that fits one chunk"}
        }

        let words = cast(u32, bytes / 4)
        var place: ClusterPagePlace
        for ref chunk, number in .chunks where chunk.words.isValid()
        {
            let run = chunk.runs.allocate(words)
            if run.first != RunAllocator.NoRun
            {
                place = {cast(u32, number), run, bytes}
                break
            }
        }

        if place.chunk == NoChunk
        {
            let number = try .addChunk(device, words, room)
            if number == NoChunk
            {
                return place
            }

            place = {number, .chunks[number].runs.allocate(words), bytes}
        }

        .chunks[place.chunk].pages += 1
        .payloadBytes += bytes
        return place
    }

    // Writes the page into its reservation. The owner releases or publishes the page
    // after any captured transfer retires. A caller that fails to write releases the reservation.
    mtd writeReserved(device: IDevice, place: ClusterPagePlace, source: [..] const u8,
                      loader: maybe *Streaming.Loader = null, request: Streaming.Request = {}, mapped: maybe *MappedUpload = null) fail
        where device keeps loader
        where ends loader
    {
        // A captured transfer reads its bytes after this call: the draft keeps the widened copy.
        var widened = ClusterPage.widened(source)
        let page    = widened.isEmpty() ? source : widened.toSlice()
        if place.chunk >= .chunks.count or not .chunks[place.chunk].words.isValid() or page.count != place.bytes
        {
            fail Errors.BadParameterError{"a cluster write must fill its reserved range"}
        }

        let buffer = .chunks[place.chunk].words
        var capture: maybe *VulkanDevice
        if device is VulkanDevice as vulkan where vulkan.capturesTransfers()
        {
            capture = vulkan
            if loader
            {
                try keepStreamRead(vulkan, loader, request)
            }
        }

        let offset = place.byteOffset()
        if capture and mapped
        {
            Swag.assert(loader and widened.isEmpty() and page.buffer == mapped.bytes.buffer)
            try capture.writeBufferFromUpload(buffer, mapped.buffer, offset, 0, page.count)
        }
        else
        {
            try device.writeBuffer(buffer, offset, page)
            if capture and not widened.isEmpty()
            {
                capture.holdTransferBytes(#move widened)
            }
        }
    }

    // Reserves a page and writes it with 16-bit indices. A failed write returns its run.
    mtd place(device: IDevice, source: [..] const u8, room = Swag.U64.Max,
              loader: maybe *Streaming.Loader = null, request: Streaming.Request = {}, mapped: maybe *MappedUpload = null)->ClusterPagePlace fail
        where device keeps loader
        where ends loader
    {
        let head  = ClusterPage.viewOf(source).head()
        let added = head.layout & ClusterPage.WideIndices ? 0 : ClusterPage.widenedBytes((head.counts >> 16) * 3)
        let place = try .reserve(device, source.count + added, room)
        if place.chunk == NoChunk
        {
            return place
        }

        defer #fail .release(device, place)
        try .writeReserved(device, place, source, loader, request, mapped)
        return place
    }

    // Frees the run of a page, and its chunk with its last page.
    mtd release(device: IDevice, place: ClusterPagePlace)
    {
        if place.chunk == NoChunk
        {
            return
        }

        let chunk = ref .chunks[place.chunk]
        chunk.runs.release(place.words)
        chunk.pages -= 1
        .payloadBytes -= place.bytes
        if not chunk.pages
        {
            .releaseChunk(device, chunk)
        }
    }

    mtd const totalCommittedBytes()->u64 => .committedBytes + .retiringBytes

    mtd collectRetired(device: *VulkanDevice)
    {
        var kept = 0_u64
        for chunk in .retired
        {
            if device.bufferAwaitingRetirement(chunk.buffer)
            {
                .retired[kept] = chunk
                kept += 1
            }
            else
            {
                .retiringBytes -= chunk.bytes
            }
        }

        .retired.resize(kept)
    }

    // Releases every chunk, keeping any allocations the GPU still holds charged until retirement.
    mtd releaseAll(device: IDevice)
        where ends .chunks
    {
        for ref chunk in .chunks where chunk.words.isValid()
        {
            .releaseChunk(device, chunk)
        }

        .chunks.clear()
        .payloadBytes = 0
    }

    private mtd releaseChunk(device: IDevice, chunk: *ClusterPageChunk)
    {
        .committedBytes -= chunk.bytes
        device.destroyDescriptor(chunk.storage)
        if device is VulkanDevice as vulkan
        {
            vulkan.destroyTrackedBuffer(chunk.words)
            .retired.add({chunk.words, chunk.bytes})
            .retiringBytes += chunk.bytes
        }
        else
        {
            device.destroyBuffer(chunk.words)
        }

        chunk.storage = {}
        chunk.words   = {}
        chunk.runs.free.clear()
        chunk.pages = 0
        chunk.bytes = 0
    }

    // Returns the bytes of the next chunk: those of all the live chunks, within half of what the
    // device has left, one storage binding and the reach of a corner address.
    private mtd const chunkBytes(device: IDevice)->u64
    {
        let least = cast(u64, ChunkWords + SpareWords) * 4
        let bound = device.features().maxStorageBufferBytes
        var bytes = Math.min(.committedBytes & ~3_u64, ReachWords * 4)
        if bound
        {
            bytes = Math.min(bytes, bound & ~3_u64)
        }

        if device is VulkanDevice as vulkan
        {
            bytes = Math.min(bytes, (vulkan.availableMemory() / 2) & ~3_u64)
        }

        return Math.max(bytes, least)
    }

    // Creates a chunk, in the place of a released one when there is one, and returns its number.
    private mtd addChunk(device: IDevice, words: u32, room: u64)->u32 fail
    {
        let minimum = cast(u64, words + SpareWords) * 4
        var desc = BufferDesc{size: Math.min(room & ~3_u64, .chunkBytes(device)), usage: .Storage | .Index}
        if desc.size < minimum
        {
            return NoChunk
        }

        var committed = desc.size
        if device is VulkanDevice
        {
            let memory = try device.bufferMemory(desc)
            committed = memory.size
            if committed > room
            {
                desc.size = Math.min(desc.size, room - room % Math.max(memory.alignment, 4))
                if desc.size < minimum
                {
                    return NoChunk
                }

                committed = (try device.bufferMemory(desc)).size
                if committed > room
                {
                    return NoChunk
                }
            }
        }

        var number = cast(u32, .chunks.count)
        for chunk, index in .chunks where not chunk.words.isValid()
        {
            number = cast(u32, index)
            break
        }

        // The shaders read the pages from storage; keep the guard words outside the run allocator.
        var chunk: ClusterPageChunk
        chunk.words = try device.createBuffer(desc, [])
        chunk.bytes = committed
        .committedBytes += committed
        defer #fail .releaseChunk(device, ref chunk)
        chunk.storage = try device.createBufferDescriptor(chunk.words, 0, 0)
        chunk.runs    = RunAllocator.create(cast(u32, desc.size / 4) - SpareWords, PageUnit)
        if number == .chunks.count
        {
            .chunks.add(#move chunk)
        }
        else
        {
            .chunks[number] = #move chunk
        }

        return number
    }
}
