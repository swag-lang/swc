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

// One set of buffers of the page pool, shared by the pages of the primitives of one vertex layout.
struct ClusterPageChunk
{
    extraStride: u32     // Bytes of the second stream of a vertex, zero for none.
    vertices:    BufferHandle
    extras:      BufferHandle
    indices:     BufferHandle
    vertexRuns:  RunAllocator
    indexRuns:   RunAllocator
    pages:       u32     // Pages placed in it.
}

// Where the pool placed the geometry of one page: its vertices and its indices, which address the
// chunk's vertices from its first one, so that a draw reads them with no vertex offset.
struct ClusterPagePlace
{
    chunk:    u32 = ClusterPagePool.NoChunk
    vertices: PoolRun
    indices:  PoolRun
    bytes:    u64     // Bytes of its vertices, second stream and indices.
}

// The pages of the cluster hierarchies of a renderer drawn from the GPU's cut (std.prism.012),
// in a few large sets of buffers instead of one set per page, so that the clusters of every page
// of one primitive draw from one indirect draw per chunk ([[GpuClusterCut]]). The CPU draws them
// as it draws any page, a cluster being a range of indices of its chunk.
//
// A chunk holds the pages of one vertex layout. A page goes to the first chunk of its layout with
// room for its vertices and its indices, or to a new chunk; a chunk is released with its last
// page. A write reaches the chunk after the work already submitted, which may still read the
// page that occupied the run before.
struct ClusterPagePool
{
    chunks: Array!{ClusterPageChunk}
}

impl ClusterPagePool
{
    const NoChunk = Swag.U32.Max

    // Elements of the buffers of one chunk.
    const ChunkVertices = 1_u32 << 17
    const ChunkIndices  = 1_u32 << 19

    // Writes the vertices, second stream and indices of a page, whose second stream holds
    // `extraStride` bytes a vertex, into a chunk, its indices moved past the vertices before its own.
    mtd place(device: IDevice, geometry: GeometryView, extraStride: u32)->ClusterPagePlace fail
    {
        let vertexCount = cast(u32, geometry.vertices.count)
        let indexCount  = cast(u32, geometry.indices.count)
        Swag.assert(vertexCount <= ChunkVertices and indexCount <= ChunkIndices, "a page exceeds a chunk of the pool")

        var result: #returntype
        for ref chunk, number in .chunks where chunk.extraStride == extraStride and chunk.vertices.isValid()
        {
            let vertexFirst = chunk.vertexRuns.allocate(vertexCount)
            if vertexFirst == RunAllocator.NoRun
            {
                continue
            }

            let indexFirst = chunk.indexRuns.allocate(indexCount)
            if indexFirst == RunAllocator.NoRun
            {
                chunk.vertexRuns.release({vertexFirst, vertexCount})
                continue
            }

            result = {cast(u32, number), {vertexFirst, vertexCount}, {indexFirst, indexCount}}
            break
        }

        if result.chunk == NoChunk
        {
            result = {try .addChunk(device, extraStride), {0, vertexCount}, {0, indexCount}}
            let chunk = ref .chunks[result.chunk]
            discard chunk.vertexRuns.allocate(vertexCount)
            discard chunk.indexRuns.allocate(indexCount)
        }

        let chunk = ref .chunks[result.chunk]
        defer #fail
        {
            chunk.vertexRuns.release(result.vertices)
            chunk.indexRuns.release(result.indices)
        }

        var indices: Array!{u32}
        indices.reserve(indexCount)
        for index in geometry.indices
        {
            indices.add(index + result.vertices.first)
        }

        let vertexBytes = Swag.makeSlice(cast([*] const u8, geometry.vertices.buffer), geometry.vertices.count * #sizeof(Vertex))
        try device.writeBuffer(chunk.vertices, cast(u64, result.vertices.first) * #sizeof(Vertex), vertexBytes)
        try device.writeBuffer(chunk.indices, cast(u64, result.indices.first) * #sizeof(u32), Swag.makeSlice(cast([*] const u8, indices.toSlice().buffer), indexCount * #sizeof(u32)))
        if extraStride and geometry.extras.count
        {
            let extraBytes = Swag.makeSlice(cast([*] const u8, geometry.extras.buffer), geometry.extras.count * #sizeof(f32))
            try device.writeBuffer(chunk.extras, cast(u64, result.vertices.first) * extraStride, extraBytes)
        }

        chunk.pages  += 1
        result.bytes = vertexBytes.count + cast(u64, indexCount) * #sizeof(u32) + geometry.extras.count * #sizeof(f32)
        return result
    }

    // Frees the runs of a page, and its chunk with its last page.
    mtd release(device: IDevice, place: ClusterPagePlace)
    {
        if place.chunk == NoChunk
        {
            return
        }

        let chunk = ref .chunks[place.chunk]
        chunk.vertexRuns.release(place.vertices)
        chunk.indexRuns.release(place.indices)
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
    }

    // Creates a chunk for vertices whose second stream holds `extraStride` bytes, in the place of a
    // released one when there is one, and returns its number.
    private mtd addChunk(device: IDevice, extraStride: u32)->u32 fail
    {
        var number = cast(u32, .chunks.count)
        for chunk, index in .chunks where not chunk.vertices.isValid()
        {
            number = cast(u32, index)
            break
        }

        // A visibility-buffer resolve fetches the triangles it shades from storage.
        let storage = device.features().storageBuffers ? BufferUsage.Storage : BufferUsage.None
        var chunk: ClusterPageChunk
        defer #fail chunk.release(device)
        chunk.extraStride = extraStride
        chunk.vertices    = try device.createBuffer(BufferDesc{size: cast(u64, ChunkVertices) * #sizeof(Vertex), usage: BufferUsage.Vertex | storage}, [])
        chunk.indices     = try device.createBuffer(BufferDesc{size: cast(u64, ChunkIndices) * #sizeof(u32), usage: BufferUsage.Index | storage}, [])
        if extraStride
        {
            chunk.extras = try device.createBuffer(BufferDesc{size: cast(u64, ChunkVertices) * extraStride, usage: BufferUsage.Vertex | storage}, [])
        }

        chunk.vertexRuns = RunAllocator.create(ChunkVertices)
        chunk.indexRuns  = RunAllocator.create(ChunkIndices)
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
        device.destroyBuffer(.vertices)
        device.destroyBuffer(.extras)
        device.destroyBuffer(.indices)
        .vertices = {}
        .extras   = {}
        .indices  = {}
        .vertexRuns.free.clear()
        .indexRuns.free.clear()
        .pages = 0
    }
}
