#global internal

using Core, Core.Math

// A run of elements of a buffer of the page pool.
struct PoolRun
{
    first: u32
    count: u32
}

// Hands out runs of a fixed number of elements, the first free run that fits; freed runs merge
// with their neighbours.
struct RunAllocator
{
    free: Array!{PoolRun}     // Free runs in increasing order, never adjacent.
}

impl RunAllocator
{
    const NoRun = Swag.U32.Max

    func create(capacity: u32)->RunAllocator
    {
        var result: #returntype
        result.free.add({0, capacity})
        return result
    }

    // Returns the first element of a run of `count` elements, or `NoRun` when none is free.
    mtd allocate(count: u32)->u32
    {
        for ref run, index in .free where run.count >= count
        {
            let first = run.first
            run.first += count
            run.count -= count
            if not run.count
            {
                .free.removeAtOrdered(index)
            }

            return first
        }

        return NoRun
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

// Where the pool placed one page: the run of words it takes in its chunk.
struct ClusterPagePlace
{
    chunk: u32 = ClusterPagePool.NoChunk
    words: PoolRun
    bytes: u64     // Bytes of the page.
}

impl ClusterPagePlace
{
    // Returns the corner address of the first corner of the page: its first word above the
    // `CornerBits` bits of its corner. An indexed draw of the page takes it as its vertex offset
    // over the indices of the page, so that each vertex of the draw names its page and its place
    // there (`shaders/clusterpage.swg`).
    mtd const corner()->u32 => .words.first << ClusterPagePool.CornerBits

    // Returns the first index of the page, among the 16-bit indices of its chunk.
    mtd const firstIndex()->u32 => (.words.first + ClusterPage.HeadWords) * 2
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
// with its last page. A write reaches the chunk after the work already submitted, which may still
// read the page that occupied the run before.
struct ClusterPagePool
{
    chunks:         Array!{ClusterPageChunk}
    payloadBytes:   u64     // Placed pages, including pending transfers.
    committedBytes: u64     // Allocations of the live chunk buffers.
}

impl ClusterPagePool
{
    const NoChunk = Swag.U32.Max

    // The file of the shaders that read the pages.
    const SwagFile = #run swagFile("clusterpage.swg", #include("../shaders/clusterpage.swg"))

    // Words of one chunk, and bits of the corner of a page in a corner address: the address of
    // the last corner of the last word fits the 31 bits of a vertex offset.
    const ChunkWords = 1_u32 << 21
    const SpareWords = 4_u32     // After the pages: the last fields of the last one are read with the words that follow.
    const CornerBits = Shading.ClusterPageCornerBits

    #assert(ClusterPage.MaxVertices <= (1_u64 << CornerBits))
    #assert(MeshPageCook.ClusterTriangles * 3 <= (1_u64 << CornerBits))

    // Writes the page `source` into a chunk, with 16-bit indices.
    mtd place(device: IDevice, source: [..] const u8)->ClusterPagePlace fail
    {
        // A captured transfer reads its bytes after this call: the draft keeps the widened copy.
        var widened = ClusterPage.widened(source)
        let page    = widened.isEmpty() ? source : widened.toSlice()

        let words = cast(u32, page.count / 4)
        Swag.assert(page.count % 4 == 0 and words <= ChunkWords, "a page exceeds a chunk of the pool")

        var result: #returntype
        for ref chunk, number in .chunks where chunk.words.isValid()
        {
            let first = chunk.runs.allocate(words)
            if first != RunAllocator.NoRun
            {
                result = {cast(u32, number), {first, words}}
                break
            }
        }

        if result.chunk == NoChunk
        {
            result = {try .addChunk(device), {0, words}}
            discard .chunks[result.chunk].runs.allocate(words)
        }

        let chunk = ref .chunks[result.chunk]
        defer #fail
        {
            if chunk.pages
            {
                chunk.runs.release(result.words)
            }
            else
            {
                .releaseChunk(device, chunk)
            }
        }

        try device.writeBuffer(chunk.words, cast(u64, result.words.first) * 4, page)
        if device is VulkanDevice as vulkan where vulkan.capturesTransfers() and not widened.isEmpty()
        {
            vulkan.holdTransferBytes(#move widened)
        }

        chunk.pages   += 1
        result.bytes   = page.count
        .payloadBytes += result.bytes
        return result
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

    // Releases every chunk.
    mtd releaseAll(device: IDevice)
        where ends .chunks
    {
        for ref chunk in .chunks
        {
            chunk.release(device)
        }

        .chunks.clear()
        .payloadBytes   = 0
        .committedBytes = 0
    }

    private mtd releaseChunk(device: IDevice, chunk: *ClusterPageChunk)
    {
        .committedBytes -= chunk.bytes
        chunk.release(device)
    }

    // Creates a chunk, in the place of a released one when there is one, and returns its number.
    private mtd addChunk(device: IDevice)->u32 fail
    {
        var number = cast(u32, .chunks.count)
        for chunk, index in .chunks where not chunk.words.isValid()
        {
            number = cast(u32, index)
            break
        }

        // The shaders read the pages from storage; a device without storage buffers draws no cluster.
        let desc = BufferDesc{size: cast(u64, ChunkWords + SpareWords) * 4, usage: .Storage | .Index}
        var chunk: ClusterPageChunk
        defer #fail chunk.release(device)
        chunk.bytes   = desc.size
        if device is VulkanDevice
        {
            chunk.bytes = (try device.bufferMemory(desc)).size
        }

        chunk.words   = try device.createBuffer(desc, [])
        chunk.storage = try device.createBufferDescriptor(chunk.words, 0, 0)
        chunk.runs    = RunAllocator.create(ChunkWords)
        .committedBytes += chunk.bytes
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

impl ClusterPageChunk
{
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.storage)
        device.destroyBuffer(.words)
        .storage = {}
        .words   = {}
        .runs.free.clear()
        .pages = 0
        .bytes = 0
    }
}
