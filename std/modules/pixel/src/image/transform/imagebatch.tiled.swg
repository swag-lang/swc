#global #[Swag.StrictSafety]
#global internal

using Core

private const TableBytes = 256_u64
private const BufferBytesPerPixel = 3_u64 * 4 // Upload, in-place storage and readback.

struct ImageTileLayout
{
    width, count: u32
    pixels: u64
}

// Storage is a flat array of independent words. The dispatch shape need not
// follow the source row stride, so even a row wider than the budget works.
func imageTileLayout(bytes, budget: u64, device: maybe Gpu.IDevice)->ImageTileLayout
{
    if budget < TableBytes + BufferBytesPerPixel or bytes == 0
    {
        return {}
    }

    var capacity = Math.min(Math.min((budget - TableBytes) / BufferBytesPerPixel, ImageMapStorageBytes / 4), bytes / 4)
    var width = 4096_u64
    var rows = 8_u64 * 65535
    if device
    {
        let limits = device.features()
        if not limits.compute or not limits.storageBuffers or limits.maxStorageBufferBytes < TableBytes or limits.maxDispatchGroups[2] == 0
        {
            return {}
        }
        capacity = Math.min(capacity, limits.maxStorageBufferBytes / 4)
        width = Math.min(width, cast(u64, limits.maxDispatchGroups[0]) * 8)
        rows = Math.min(rows, cast(u64, limits.maxDispatchGroups[1]) * 8)
    }

    width = Math.min(width, capacity)
    if width == 0 or rows == 0
    {
        return {}
    }

    // A final incomplete row is its own dispatch. No shader reads padding.
    let pixels = width * Math.min(rows, capacity / width)
    let rest = (bytes / 4) % pixels
    let count = (bytes / 4) / pixels + (rest >= width ? 1_u64 : 0) + (rest % width != 0 ? 1_u64 : 0)
    if count > Swag.U32.Max
    {
        return {}
    }
    return {cast(u32, width), cast(u32, count), pixels}
}

func imageTileDecision(placement: Swag.ComputePlacement, profile: maybe *const Swag.ComputeProfile,
                       bytes, steps: u64, layout: ImageTileLayout, legal, open: bool)->Swag.ComputeDecision
{
    if placement != .Auto or not profile or not legal
    {
        return Swag.chooseCompute(placement, {}, profile)
    }

    var costs = deref profile
    if costs.submitWaitUs > Swag.U64.Max / layout.count or steps > Swag.U64.Max / (bytes / 4)
    {
        return {.Cpu, .Unsupported}
    }
    costs.submitWaitUs *= layout.count
    let work = Swag.ComputeWork{nativeUnits: bytes / 4 * steps, gpuUnits: bytes / 4,
                                uploadBytes: bytes + TableBytes, downloadBytes: bytes,
                                deviceBytes: layout.pixels * BufferBytesPerPixel + TableBytes,
                                pipelineMisses: 1, deviceOpen: open, gpuLegal: true}
    return Swag.chooseCompute(.Auto, work, ref costs)
}

struct ImageTileStats
{
    name: String
    tiles, uploads: u32
    submitted, waited, uploaded, downloaded: u64
    peak, memory, barriers, copies: u64
    dispatches, pipelines, reuses: u64
}

func executeImageTiles(source: *const Image, layout: ImageTileLayout, table: *const ([256] u8),
                       borrowed: maybe Gpu.IDevice, stats: *ImageTileStats, trace: bool,
                       progress: maybe func||(u32) fail)->Image fail
    where waits
    where ends stats.name
{
    if Swag.isCancelled()
    {
        fail ImageProcessingError{"Tiled image batch was cancelled"}
    }
    if borrowed
    {
        return try runImageTiles(source, layout, table, borrowed, stats, trace, progress)
    }
    let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
    defer Gpu.VulkanDevice.close(owned)
    // Recheck the opened device before allocating. The estimate used the
    // portable limits because Auto must not probe Vulkan to decide placement.
    let actual = imageTileLayout(source.byteCount, TableBytes + layout.pixels * BufferBytesPerPixel, owned)
    if actual.count == 0
    {
        fail ImageProcessingError{"Device limits do not support tiled image compute"}
    }
    return try runImageTiles(source, actual, table, owned, stats, trace, progress)
}

private func runImageTiles(source: *const Image, layout: ImageTileLayout, table: *const ([256] u8),
                           device: Gpu.IDevice, stats: *ImageTileStats, trace: bool,
                           progress: maybe func||(u32) fail)->Image fail
    where waits
    where ends stats.name
{
    let size = layout.pixels * 4
    if trace
    {
        stats.name = String.from(device.features().name)
    }

    let curve = try device.createBuffer({size: TableBytes, usage: .Storage, memory: .Upload}, Slice.asBytes(deref table))
    defer device.destroyBuffer(curve)
    stats.peak = TableBytes
    stats.uploaded = TableBytes
    let descriptor = try device.createBufferDescriptor(curve, 0, TableBytes)
    defer device.destroyDescriptor(descriptor)
    let upload = try device.createBuffer({size: size, usage: .CopySource, memory: .Upload}, [])
    defer device.destroyBuffer(upload)
    stats.peak += size
    let storage = try createImageComputeBuffer(device, size, [], .Storage | .CopySource | .CopyDest)
    defer releaseImageComputeBuffer(device, storage)
    stats.peak += size
    let readback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)
    stats.peak += size

    let input = try device.mapBuffer(upload)
    let output = try device.mapBuffer(readback)
    var compute: Gpu.ComputeContext
    try compute.open(device)
    defer compute.close()
    var result = source.createSimilar(source.width, source.height)
    var offset: u64
    var commands: Gpu.CommandList
    for tile in layout.count
    {
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Tiled image batch was cancelled"}
        }
        let available = Math.min(layout.pixels, (source.byteCount - offset) / 4)
        let width = Math.min(available, cast(u64, layout.width))
        let height = available / width
        let bytes = width * height * 4
        Slice.copy(input[until bytes], source.pixels.toSlice()[offset until offset + bytes])
        try device.flushBuffer(upload, 0, bytes)
        stats.uploads += 1
        stats.uploaded += bytes

        commands.clear()
        commands.barrier(Gpu.Barrier.ofBuffer(upload, .AnyRead, .CopySource))
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .AnyRead, .CopyDest))
        commands.copyBuffer(upload, 0, storage.handle, 0, bytes)
        commands.barrier(Gpu.Barrier.ofBuffer(upload, .CopySource, .AnyRead))
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .CopyDest, .ShaderWrite))
        try recordColorTableGpu(ref commands, ref compute, storage.descriptor, descriptor, cast(u32, width), cast(u32, height))
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(storage.handle, 0, readback, 0, bytes)
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .CopySource, .AnyRead))
        if trace
        {
            let observed = observeImageCommands(device, ref commands, true)
            stats.barriers += observed.barriers
            stats.copies += observed.copies
            stats.memory = Math.max(stats.memory, observed.memory)
            let recorded = compute.stats()
            stats.dispatches = recorded.recordedDispatches
            stats.pipelines = recorded.pipelinesCreated
            stats.reuses = recorded.pipelineReuses
        }
        let ticket = try device.submit({lists: [ref commands]})
        stats.submitted += 1
        try device.wait(ticket)
        stats.waited += 1
        try device.invalidateBuffer(readback, 0, bytes)
        Slice.copy(result.pixels.toSlice()[offset until offset + bytes], output[until bytes])
        stats.downloaded += bytes
        stats.tiles += 1
        offset += bytes
        if progress
        {
            try progress(tile + 1)
        }
    }
    if Swag.isCancelled()
    {
        fail ImageProcessingError{"Tiled image batch was cancelled"}
    }
    result.metadata = source.metadata
    return #move result
}
