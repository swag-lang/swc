#global #[Swag.StrictSafety]

using Core

// Keep signed image pixel indices and the descriptor range portable across Vulkan devices.
internal const ImageMapStorageBytes = 128_u64 * 1024 * 1024

// Describes the source pixel reached by a destination column and stored row.
internal struct ImagePixelMap
{
    width, height: s32
    origin:        s32
    columnStep:    s32 = 1
    rowStep:       s32
    nearest:       bool
}

private struct RearrangeImagePush
{
    source, target: u32
    width, height:  u32
    inputWidth:     u32
    inputHeight:    u32
    nearest:        u32
    pixelBytes:     u32
    bytes:          u32
    gridWidth:      u32
    origin:         s32
    columnStep:     s32
    rowStep:        s32
}

// Finds floor(at * source / target) without requiring device int64 arithmetic.
private func nearestImageCoordinate(at, source, target: u32)->u32
{
    if source <= Swag.U32.Max / Math.max(at, 1_u32)
    {
        return at * source / target
    }

    // Keep the unfolded whole units and divide the remaining fractional product by
    // processing one coordinate bit at a time. The carry stays below three target
    // widths, within u32 under the checked image extent.
    let units      = source / target
    let fractional = source % target
    var extra, carry: u32
    for bit in 32_u32
    {
        carry = carry * 2 + (((at >> (31 - bit)) & 1) != 0 ? fractional : 0_u32)
        extra = 2 * extra + carry / target
        carry %= target
    }

    return at * units + extra
}

private func sourcePixel(push: RearrangeImagePush, pixel: u32)->u32
{
    let column = pixel % push.width
    let row    = pixel / push.width
    if push.nearest != 0
    {
        let x = nearestImageCoordinate(column, push.inputWidth, push.width)
        let y = nearestImageCoordinate(row, push.inputHeight, push.height)
        return y * push.inputWidth + x
    }

    return cast(u32, push.origin + cast(s32, column) * push.columnStep + cast(s32, row) * push.rowStep)
}

#[Swag.Shader.Compute(8, 8)]
private func rearrangeImageShader(push: RearrangeImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    // One invocation writes a whole storage word. Three-byte pixels can span two words.
    let index  = cell.y * push.gridWidth + cell.x
    let offset = index * 4
    if offset >= push.bytes
    {
        return
    }

    let source = Swag.Shader.readBuffer!{u32}(0, 2, push.source)
    let target = Swag.Shader.buffer!{u32}(0, 2, push.target)
    if push.pixelBytes % 4 == 0
    {
        let pixel = sourcePixel(push, offset / push.pixelBytes)
        let from  = pixel * push.pixelBytes + offset % push.pixelBytes
        target[index] = source[from / 4]
        return
    }

    var word: u32
    for lane in 4_u32
    {
        let byteIndex = offset + lane
        if byteIndex < push.bytes
        {
            let pixel  = sourcePixel(push, byteIndex / push.pixelBytes)
            let from   = pixel * push.pixelBytes + byteIndex % push.pixelBytes
            let sample = (source[from / 4] >> ((from % 4) * 8)) & 255
            word |= sample << (lane * 8)
        }
    }
    target[index] = word
}

// Even-numbered maps can reuse the input slot after their preceding pass reads it.
internal struct ImageMapSlots
{
    capacity:  [2] u64
    nextIndex: u32 = 1
}

internal impl ImageMapSlots
{
    mtd setInput(bytes: u64)
    {
        .capacity  = [(bytes + 3) & ~3_u64, 0]
        .nextIndex = 1
    }

    mtd addOutput(bytes: u64)
    {
        let rounded = (bytes + 3) & ~3_u64
        .capacity[.nextIndex] = Math.max(.capacity[.nextIndex], rounded)
        .nextIndex ^= 1
    }

    mtd const totalBytes()->u64 => .capacity[0] + .capacity[1]
}

internal struct ImageComputeBuffer
{
    handle:     Gpu.BufferHandle
    descriptor: Gpu.Descriptor
}

internal func createImageComputeBuffer(device: Gpu.IDevice, size: u64, data: [..] const u8 = [])->ImageComputeBuffer fail
{
    let handle = try device.createBuffer({size: size, usage: .Storage | .CopySource}, data)
    defer #fail device.destroyBuffer(handle)
    let descriptor = try device.createBufferDescriptor(handle, 0, size)
    return {handle, descriptor}
}

internal func releaseImageComputeBuffer(device: Gpu.IDevice, buffer: ImageComputeBuffer)
{
    device.destroyDescriptor(buffer.descriptor)
    device.destroyBuffer(buffer.handle)
}

private func recordImageMap(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                            source, target: ImageComputeBuffer, map: ImagePixelMap,
                            inputWidth, inputHeight: s32, pixelBytes: u8, outputBytes: u64) fail
    where ends commands.commands
{
    let wordCount  = cast(u32, (outputBytes + 3) / 4)
    let gridWidth  = Math.min(wordCount, 4096_u32)
    let gridHeight = (wordCount + gridWidth - 1) / gridWidth
    let push = RearrangeImagePush{source: source.descriptor.index, target: target.descriptor.index,
                                  width: cast(u32, map.width), height: cast(u32, map.height),
                                  inputWidth: cast(u32, inputWidth), inputHeight: cast(u32, inputHeight),
                                  nearest: map.nearest ? 1_u32 : 0_u32, pixelBytes: cast(u32, pixelBytes),
                                  bytes: cast(u32, outputBytes), gridWidth: gridWidth,
                                  origin: map.origin, columnStep: map.columnStep, rowStep: map.rowStep}
    try compute.dispatch(commands, rearrangeImageShader, push, gridWidth, gridHeight)
}

internal enum ImageComputePassKind
{
    Map
    ColorTable
    Convolve
    WeightedResize
}

internal struct ImageComputePass
{
    kind:   ImageComputePassKind
    map:    ImagePixelMap
    table:  [256] u8
    kernel = Image.Kernel.GaussianBlur3x3Light
    mode = Image.ResizeMode.Nearest
}

internal struct ImageBatchReadback
{
    image:                       Image
    histogram:                   ImageHistogram
    imageUploads:                u32
    uploadedImageBytes:          u64
    uploadedTableBytes:          u64
    uploadedHistogramStateBytes: u64
    downloadedBytes:             u64
    downloadedHistogramBytes:    u64
    computeStats:                 Gpu.ComputeContextStats
    barriers:                    u64
    deviceMemoryBytes:           u64  // Live heap usage immediately before submit, when tracing.
}

impl Image
{
    internal mtd const checkPixelMapCompute() fail
    {
        if not .isValid() or .byteCount > ImageMapStorageBytes
        {
            fail ImageProcessingError{"GPU image rearrangement needs valid packed pixels within the compute buffer limit"}
        }
    }

    internal mtd const rearrangedGpu(map: ImagePixelMap, device: Gpu.IDevice)->Image fail
    {
        var result = try .executeImagePassesGpu([ImageComputePass{map: map}], device)
        return #move result.image
    }

    internal mtd const rearrangedBatchGpu(maps: [..] const ImagePixelMap, device: Gpu.IDevice,
                                          colorTable: maybe *const ([256] u8) = null,
                                          histogramOptions: maybe *const ImageHistogramOptions = null, trace = false)->ImageBatchReadback fail
    {
        var passes: Array!{ImageComputePass}
        for ref map in maps
        {
            passes.add({map: deref map})
        }
        if let table = colorTable
        {
            passes.add({kind: .ColorTable, table: deref table})
        }
        return try .executeImagePassesGpu(passes.toSlice(), device, histogramOptions, trace)
    }

    internal mtd const executeImagePassesGpu(passes: [..] const ImageComputePass, device: Gpu.IDevice,
                                            histogramOptions: maybe *const ImageHistogramOptions = null, trace = false)->ImageBatchReadback fail
    {
        try .checkPixelMapCompute()
        if histogramOptions
        {
            try .checkStraightByteColorFormat()
            if Swag.isCancelled()
            {
                fail ImageProcessingError{"Image histogram was cancelled"}
            }
        }

        let bytes = .byteCount
        var slots: ImageMapSlots
        slots.setInput(bytes)
        var width       = .width
        var height      = .height
        var outputBytes = bytes
        for pass in passes
        {
            switch pass.kind
            {
            case .Map:
                width  = pass.map.width
                height = pass.map.height
                if width <= 0 or height <= 0
                {
                    fail ImageProcessingError{"GPU image rearrangement needs a positive output extent"}
                }
                let pixels = cast(u64, width) * cast(u64, height)
                if pixels > ImageMapStorageBytes / .bytesPerPixel
                {
                    fail ImageProcessingError{"Rearranged image exceeds the compute buffer limit"}
                }
                outputBytes = pixels * .bytesPerPixel
                slots.addOutput(outputBytes)

            case .ColorTable:
                try .checkStraightByteColorFormat()

            case .Convolve:
                try .checkStraightByteColorFormat()
                try checkByteKernel(pass.kernel, width, height)
                slots.addOutput(outputBytes)

            case .WeightedResize:
                try .checkStraightByteColorFormat()
                if not supportsWeightedResizeFloat(device)
                {
                    fail ImageProcessingError{"GPU weighted resize needs strict 32-bit floating-point controls"}
                }
                if not validWeightedResizeExtent(width, height, pass.map.width, pass.map.height, .bytesPerPixel)
                {
                    fail ImageProcessingError{"Weighted resize exceeds the compute extent limits"}
                }
                width  = pass.map.width
                height = pass.map.height
                outputBytes = cast(u64, width) * cast(u64, height) * .bytesPerPixel
                slots.addOutput(outputBytes)
            }
        }

        var boundBuffers: Array!{ImageComputeBuffer}
        defer
        {
            for entry in boundBuffers
            {
                releaseImageComputeBuffer(device, entry)
            }
        }

        let inputBytes = (bytes + 3) & ~3_u64
        let pixels     = .pixels.toSlice()
        let fullWords  = bytes & ~3_u64
        let input      = try createImageComputeBuffer(device, slots.capacity[0], pixels[until fullWords])
        boundBuffers.add(input)
        var uploadCount = fullWords ? 1_u32 : 0_u32
        if fullWords < bytes
        {
            var tail: [4] u8
            Slice.copy(tail[until bytes - fullWords], pixels[fullWords to])
            try device.writeBuffer(input.handle, fullWords, tail)
            uploadCount += 1
        }

        var alternate: ImageComputeBuffer
        if slots.capacity[1] != 0
        {
            alternate = try createImageComputeBuffer(device, slots.capacity[1])
            boundBuffers.add(alternate)
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        var tracker: Gpu.ComputeResourceTracker
        var commands: Gpu.CommandList
        var latest = input
        var swapOnWrite = false
        var tableBytes: u64
        width       = .width
        height      = .height
        outputBytes = bytes
        for ref pass in passes
        {
            if pass.kind == .ColorTable
            {
                let data = Slice.asBytes(pass.table)
                let binding = try createImageComputeBuffer(device, data.count, data)
                boundBuffers.add(binding)
                tableBytes += data.count
                tracker.transition(ref commands, [Gpu.ComputeAccess.read(binding.handle), Gpu.ComputeAccess.write(latest.handle)])
                try recordColorTableGpu(ref commands, ref compute, latest.descriptor, binding.descriptor, cast(u32, width), cast(u32, height))
                continue
            }

            let target = swapOnWrite ? input : alternate
            if pass.kind == .WeightedResize
            {
                let resize = WeightedResizePass{sourceWidth: width, sourceHeight: height, width: pass.map.width, height: pass.map.height,
                                                region: {width: pass.map.width, height: pass.map.height}, mode: pass.mode,
                                                bytePixels: true, straightAlpha: true}
                tableBytes += try recordWeightedResizeGpu(ref commands, ref compute, ref tracker, device,
                                                          ref boundBuffers, latest, target, resize)
                width  = pass.map.width
                height = pass.map.height
                outputBytes = cast(u64, width) * cast(u64, height) * .bytesPerPixel
            }
            else
            {
                tracker.transition(ref commands, [Gpu.ComputeAccess.read(latest.handle), Gpu.ComputeAccess.write(target.handle)])
                if pass.kind == .Map
                {
                    let map = pass.map
                    outputBytes = cast(u64, map.width) * cast(u64, map.height) * .bytesPerPixel
                    try recordImageMap(ref commands, ref compute, latest, target, map, width, height, .bytesPerPixel, outputBytes)
                    width  = map.width
                    height = map.height
                }
                else
                {
                    try recordByteKernelGpu(ref commands, ref compute, latest.descriptor, target.descriptor, pass.kernel, width, height)
                }
            }
            latest = target
            swapOnWrite = not swapOnWrite
        }

        var histogram: ImageHistogram
        var histogramBuffer: Gpu.BufferHandle
        var histogramStateBytes, histogramBytes, histogramPixels: u64
        if let options = histogramOptions
        {
            histogram = ImageHistogram.create(.pixelFormat, options.thresholds)
            let shape = Image.describe(width, height, .pixelFormat, .alphaMode)
            let area = countedRegion(ref shape, options.region)
            if area.width > 0 and area.height > 0
            {
                let ties = byteLumaTies()
                let tieData = Slice.asBytes(ties)
                let tieBinding = try createImageComputeBuffer(device, tieData.count, tieData)
                boundBuffers.add(tieBinding)
                var counters: [ByteHistogramCounterCount] u32
                let counterData = Slice.asBytes(counters)
                let stats = try createImageComputeBuffer(device, counterData.count, counterData)
                boundBuffers.add(stats)
                histogramBuffer = stats.handle
                histogramBytes = counterData.count
                histogramStateBytes = counterData.count + tieData.count
                tracker.transition(ref commands, [Gpu.ComputeAccess.read(latest.handle), Gpu.ComputeAccess.read(tieBinding.handle),
                                                  Gpu.ComputeAccess.write(stats.handle)])
                histogramPixels = try recordByteHistogramGpu(ref commands, ref compute, latest.descriptor, tieBinding.descriptor,
                                                              stats.descriptor, ref shape, deref options)
            }
        }

        tracker.restore(ref commands)
        let storageBytes = (outputBytes + 3) & ~3_u64
        let readbackBytes = storageBytes + histogramBytes
        let readback = try device.createBuffer({size: readbackBytes, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        commands.barrier(Gpu.Barrier.ofBuffer(latest.handle, .AnyRead, .CopySource))
        commands.copyBuffer(latest.handle, 0, readback, 0, storageBytes)
        if histogramBuffer.id
        {
            commands.barrier(Gpu.Barrier.ofBuffer(histogramBuffer, .AnyRead, .CopySource))
            commands.copyBuffer(histogramBuffer, 0, readback, storageBytes, histogramBytes)
        }

        var deviceMemoryBytes: u64
        if trace
        {
            let memory = device.memoryStatus()
            for heap in memory.heaps[until memory.heapCount]
            {
                deviceMemoryBytes += heap.usage
            }
        }

        try device.wait(try device.submit({lists: [ref commands]}))
        if histogramOptions and Swag.isCancelled()
        {
            fail ImageProcessingError{"Image histogram was cancelled"}
        }
        try device.invalidateBuffer(readback, 0, readbackBytes)
        let mapped = try device.mapBuffer(readback)

        var image = .createSimilar(width, height)
        Slice.copy(image.pixels.toSlice(), mapped[until outputBytes])
        if histogramBuffer.id
        {
            var counters: [ByteHistogramCounterCount] u32
            Slice.copy(Slice.asMutableBytes(counters), mapped[storageBytes until readbackBytes])
            histogram.setByteCounts(ref counters, histogramPixels)
        }

        var barriers = 0_u64
        if trace
        {
            for command in commands.commands where command.kind == .Barrier
            {
                barriers += 1
            }
        }
        return {image: #move image, histogram: #move histogram, imageUploads: uploadCount, uploadedImageBytes: inputBytes,
                uploadedTableBytes: tableBytes, uploadedHistogramStateBytes: histogramStateBytes,
                downloadedBytes: storageBytes, downloadedHistogramBytes: histogramBytes,
                computeStats: compute.stats(), barriers: barriers, deviceMemoryBytes: deviceMemoryBytes}
    }
}
