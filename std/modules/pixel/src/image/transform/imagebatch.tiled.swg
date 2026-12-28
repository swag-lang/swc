#global #[Swag.StrictSafety]
#global internal

using Core

private const TableBytes = 256_u64
private const BufferBytesPerPixel = 3_u64 * 4 // Upload, in-place storage and readback.

struct ImageTileLayout
{
    width, count: u32
    pixels: u64
    stagedPixels: u64
    halo: u32
}

// A convolution stripe covers full rows, plus the neighboring rows of its box on
// both sides. A mapped source and a writable target cover the staged rows. Only the
// stripe itself needs readback storage.
func imageConvolutionTileLayout(source: *const Image, budget: u64, kernel: Image.Kernel,
                               device: maybe Gpu.IDevice)->ImageTileLayout
{
    let values = cast([..] const s32, kernel)
    if values.count < 2 or (values[0] != 3 and values[0] != 5)
    {
        return {}
    }

    let halo = cast(u32, values[0] / 2)
    let width = cast(u64, source.width)
    let height = cast(u64, source.height)
    let rowBytes = width * 4
    var maxStagedRows = Math.min(height, ImageMapStorageBytes / rowBytes)
    if device
    {
        let limits = device.features()
        if not limits.compute or not limits.storageBuffers or width > cast(u64, limits.maxDispatchGroups[0]) * 8 or
           limits.maxDispatchGroups[2] == 0
        {
            return {}
        }
        maxStagedRows = Math.min(maxStagedRows, limits.maxStorageBufferBytes / rowBytes,
                                 cast(u64, limits.maxDispatchGroups[1]) * 8)
    }
    else if width > 8 * 65535
    {
        return {}
    }
    maxStagedRows = Math.min(maxStagedRows, 8_u64 * 65535)

    var low = 0_u64
    var high = maxStagedRows
    while low < high
    {
        let core = low + (high - low + 1) / 2
        let staged = Math.min(height, core + 2 * halo)
        if staged <= maxStagedRows and (2 * staged + core) * rowBytes <= budget
        {
            low = core
        }
        else
        {
            high = core - 1
        }
    }
    if low == 0
    {
        return {}
    }
    return {width: cast(u32, width), count: cast(u32, (height + low - 1) / low), pixels: low * width,
            stagedPixels: Math.min(height, low + 2 * halo) * width, halo: halo}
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
    let convolution = layout.halo != 0
    let pixels = bytes / 4
    let required = convolution ? 2 * layout.stagedPixels * 4 + layout.pixels * 4 :
                   layout.pixels * BufferBytesPerPixel + TableBytes
    let workPerPixel = convolution ? cast(u64, 2 * layout.halo + 1) * (2 * layout.halo + 1) : steps
    let repeats = convolution ? 2_u64 * layout.halo + 1 : 1_u64
    if costs.submitWaitUs > Swag.U64.Max / layout.count or workPerPixel > Swag.U64.Max / pixels / repeats or
       bytes > Swag.U64.Max / repeats or (not convolution and bytes > Swag.U64.Max - TableBytes)
    {
        return {.Cpu, .Unsupported}
    }
    costs.submitWaitUs *= layout.count
    var uploaded = bytes
    if convolution
    {
        // Every interior boundary overlaps at most two halo bands.
        uploaded = (pixels + cast(u64, layout.count - 1) * (repeats - 1) * layout.width) * 4
    }
    else
    {
        uploaded += TableBytes
    }
    let work = Swag.ComputeWork{nativeUnits: pixels * workPerPixel,
                                gpuUnits: convolution ? uploaded / 4 * workPerPixel : pixels,
                                uploadBytes: uploaded, downloadBytes: bytes, deviceBytes: required,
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
                       progress: maybe func||(u32) fail, kernel = Image.Kernel.Laplacian4)->Image fail
    where waits
    where ends stats.name
{
    if Swag.isCancelled()
    {
        fail ImageProcessingError{"Tiled image batch was cancelled"}
    }
    if layout.halo != 0
    {
        if borrowed
        {
            return try runConvolutionTiles(source, layout, kernel, borrowed, stats, trace, progress)
        }
        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        let allocation = (2 * layout.stagedPixels + layout.pixels) * 4
        let actual = imageConvolutionTileLayout(source, allocation, kernel, owned)
        if actual.count == 0
        {
            fail ImageProcessingError{"Device limits do not support tiled image convolution"}
        }
        return try runConvolutionTiles(source, actual, kernel, owned, stats, trace, progress)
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
            traceImageTile(device, ref commands, ref compute, stats)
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

private func traceImageTile(device: Gpu.IDevice, commands: *const Gpu.CommandList, compute: *const Gpu.ComputeContext,
                            stats: *ImageTileStats)
{
    let observed = observeImageCommands(device, commands, true)
    stats.barriers += observed.barriers
    stats.copies += observed.copies
    stats.memory = Math.max(stats.memory, observed.memory)
    let recorded = compute.stats()
    stats.dispatches = recorded.recordedDispatches
    stats.pipelines = recorded.pipelinesCreated
    stats.reuses = recorded.pipelineReuses
}

private func runConvolutionTiles(source: *const Image, layout: ImageTileLayout, kernel: Image.Kernel,
                                 device: Gpu.IDevice, stats: *ImageTileStats, trace: bool,
                                 progress: maybe func||(u32) fail)->Image fail
    where ends stats.name
    where waits
{
    if trace
    {
        stats.name = String.from(device.features().name)
    }
    let stagedSize = layout.stagedPixels * 4
    let readbackSize = layout.pixels * 4
    let upload = try device.createBuffer({size: stagedSize, usage: .Storage, memory: .Upload}, [])
    defer device.destroyBuffer(upload)
    stats.peak = stagedSize
    let inputDescriptor = try device.createBufferDescriptor(upload, 0, stagedSize)
    defer device.destroyDescriptor(inputDescriptor)
    let storage = try createImageComputeBuffer(device, stagedSize, [], .Storage | .CopySource)
    defer releaseImageComputeBuffer(device, storage)
    stats.peak += stagedSize
    let readback = try device.createBuffer({size: readbackSize, usage: .CopyDest, memory: .Readback}, [])
    defer device.destroyBuffer(readback)
    stats.peak += readbackSize

    let mappedInput = try device.mapBuffer(upload)
    let mappedOutput = try device.mapBuffer(readback)
    let original = source.pixels.toSlice()
    let height = cast(u64, source.height)
    let rows = layout.pixels / layout.width
    let stride = cast(u64, source.rowStride)
    let halo = cast(u64, layout.halo)
    var compute: Gpu.ComputeContext
    try compute.open(device)
    defer compute.close()
    var result = source.createSimilar(source.width, source.height)
    let output = result.pixels.toSlice()
    var commands: Gpu.CommandList
    for tile in layout.count
    {
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Tiled image batch was cancelled"}
        }
        let first = cast(u64, tile) * rows
        let last = Math.min(first + rows, height)
        let inputFirst = first - Math.min(first, halo)
        let inputLast = Math.min(last + halo, height)
        let staged = (inputLast - inputFirst) * stride
        let bytes = (last - first) * stride
        Slice.copy(mappedInput[until staged], original[inputFirst * stride until inputLast * stride])
        try device.flushBuffer(upload, 0, staged)
        stats.uploads += 1
        stats.uploaded += staged

        commands.clear()
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .AnyRead, .ShaderWrite))
        try recordByteKernelGpu(ref commands, ref compute, inputDescriptor, storage.descriptor, kernel,
                                source.width, cast(s32, inputLast - inputFirst))
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(storage.handle, (first - inputFirst) * stride, readback, 0, bytes)
        commands.barrier(Gpu.Barrier.ofBuffer(storage.handle, .CopySource, .AnyRead))
        if trace
        {
            traceImageTile(device, ref commands, ref compute, stats)
        }
        let ticket = try device.submit({lists: [ref commands]})
        stats.submitted += 1
        try device.wait(ticket)
        stats.waited += 1
        try device.invalidateBuffer(readback, 0, bytes)
        Slice.copy(output[first * stride until last * stride], mappedOutput[until bytes])
        stats.downloaded += bytes
        stats.tiles += 1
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
