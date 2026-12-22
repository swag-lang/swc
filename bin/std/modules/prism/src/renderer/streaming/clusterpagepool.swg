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
    // over the indices of [[ClusterPagePool.corners]], so that each vertex of the draw names its
    // page and its corner (`shaders/clusterpage.glsl`).
    mtd const corner()->u32 => .words.first << ClusterPagePool.CornerBits
}

// The packed pages of the cluster hierarchies of a renderer (std.prism.012, std.prism.099), as
// the pack stores them ([[ClusterPage]]), in a few large storage buffers instead of one set per
// page, so that the clusters of every page of one primitive draw from one indirect draw per chunk
// ([[GpuClusterCut]]). Every path reads the pages themselves: the vertex stage of an indexed draw,
// the mesh stage, the software rasterization and the resolve of the visibility buffer decode the
// vertices they need. An indexed draw of a cluster binds `corners`, the indices zero up, as its
// index buffer: its vertex offset, the corner address of its page, gives each vertex of the draw
// its page and its corner.
//
// A page goes to the first chunk with room for its words, or to a new chunk; a chunk is released
// with its last page. A write reaches the chunk after the work already submitted, which may still
// read the page that occupied the run before.
struct ClusterPagePool
{
    chunks:  Array!{ClusterPageChunk}
    corners: BufferHandle     // The indices of one cluster, zero up, which every indexed draw of a page binds.
}

impl ClusterPagePool
{
    const NoChunk = Swag.U32.Max

    // What the shaders that read the pages insert before their code.
    const Source = #run shaderText(#include("../shaders/clusterpage.glsl"))

    // Words of one chunk, and bits of the corner of a page in a corner address: the address of
    // the last corner of the last word fits the 31 bits of a vertex offset.
    const ChunkWords = 1_u32 << 21
    const CornerBits = 10_u32

    #assert(ClusterPage.MaxVertices <= (1_u64 << CornerBits))
    #assert(MeshPageCook.ClusterTriangles * 3 <= (1_u64 << CornerBits))

    // Writes the page `page` into a chunk.
    mtd place(device: IDevice, page: [..] const u8)->ClusterPagePlace fail
    {
        let words = cast(u32, page.count / 4)
        Swag.assert(page.count % 4 == 0 and words <= ChunkWords, "a page exceeds a chunk of the pool")

        if not .corners.isValid()
        {
            var corners: [MeshPageCook.ClusterTriangles * 3] u32
            for ref corner, index in corners
            {
                deref corner = cast(u32, index)
            }

            let pixels = Swag.makeSlice(cast([*] const u8, ref corners), #sizeof(corners))
            if device is VulkanDevice as vulkan where vulkan.captureTransfers
            {
                var owned: Array!{u8}
                owned.add(pixels)
                .corners = try device.createBuffer(BufferDesc{size: #sizeof(corners), usage: BufferUsage.Index}, owned.toSlice())
                vulkan.streamDraft!.payloads.add(#move owned)
            }
            else
            {
                .corners = try device.createBuffer(BufferDesc{size: #sizeof(corners), usage: BufferUsage.Index}, pixels)
            }
        }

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
        defer #fail chunk.runs.release(result.words)
        try device.writeBuffer(chunk.words, cast(u64, result.words.first) * 4, page)
        chunk.pages  += 1
        result.bytes = page.count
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
        if not chunk.pages
        {
            chunk.release(device)
        }
    }

    // Releases every chunk.
    mtd releaseAll(device: IDevice)
    {
        for ref chunk in .chunks
        {
            chunk.release(device)
        }

        .chunks.clear()
        device.destroyBuffer(.corners)
        .corners = {}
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
        var chunk: ClusterPageChunk
        defer #fail chunk.release(device)
        chunk.words   = try device.createBuffer(BufferDesc{size: cast(u64, ChunkWords) * 4, usage: BufferUsage.Storage}, [])
        chunk.storage = try device.createBufferDescriptor(chunk.words, 0, 0)
        chunk.runs    = RunAllocator.create(ChunkWords)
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
    }
}
