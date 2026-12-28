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

internal func createImageComputeBuffer(device: Gpu.IDevice, size: u64, data: [..] const u8 = [],
                                       usage: Gpu.BufferUsage = .Storage | .CopySource)->ImageComputeBuffer fail
{
    let handle = try device.createBuffer({size: size, usage: usage}, data)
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
    Grayscale
}

internal struct ImageComputePass
{
    kind:   ImageComputePassKind
    map:    ImagePixelMap
    table:  [256] u8
    grayAmount: f32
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
    copies:                      u64
    deviceMemoryBytes:           u64  // Live heap usage immediately before submit, when tracing.
}

internal struct ImageBatchPairReadback
{
    first, second:      Image
    uploadedBytes:      u64
    downloadedBytes:    u64
    computeStats:       Gpu.ComputeContextStats
    barriers, copies:   u64
    deviceMemoryBytes:  u64
}

private struct ImagePassPlan
{
    width, height: s32
    outputBytes:   u64
    slots:         ImageMapSlots
}

private func planImagePasses(source: *const Image, passes: [..] const ImageComputePass, device: Gpu.IDevice,
                              readOnlyInput: bool)->ImagePassPlan fail
{
    let bytes = source.byteCount
    var slots: ImageMapSlots
    if not readOnlyInput
    {
        slots.setInput(bytes)
    }
    var width       = source.width
    var height      = source.height
    var outputBytes = bytes
    for pass, index in passes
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
            if pixels > ImageMapStorageBytes / source.bytesPerPixel
            {
                fail ImageProcessingError{"Rearranged image exceeds the compute buffer limit"}
            }
            outputBytes = pixels * source.bytesPerPixel
            slots.addOutput(outputBytes)

        case .ColorTable:
            try source.checkStraightByteColorFormat()
            if readOnlyInput and index == 0
            {
                slots.addOutput(bytes)
            }

        case .Grayscale:
            try source.checkStraightByteColorFormat()
            if width > ByteGrayscaleMaxSide or height > ByteGrayscaleMaxSide
            {
                fail ImageProcessingError{"Image batch grayscale exceeds the compute extent"}
            }
            slots.addOutput(outputBytes)

        case .Convolve:
            try source.checkStraightByteColorFormat()
            try checkByteKernel(pass.kernel, width, height)
            slots.addOutput(outputBytes)

        case .WeightedResize:
            try source.checkStraightByteColorFormat()
            if not supportsWeightedResizeFloat(device)
            {
                fail ImageProcessingError{"GPU weighted resize needs strict 32-bit floating-point controls"}
            }
            if not validWeightedResizeExtent(width, height, pass.map.width, pass.map.height, source.bytesPerPixel)
            {
                fail ImageProcessingError{"Weighted resize exceeds the compute extent limits"}
            }
            width  = pass.map.width
            height = pass.map.height
            outputBytes = cast(u64, width) * cast(u64, height) * source.bytesPerPixel
            slots.addOutput(outputBytes)
        }
    }
    return {width, height, outputBytes: outputBytes, slots: slots}
}

private struct ImagePassStorage
{
    input:         ImageComputeBuffer
    writable:      [2] ImageComputeBuffer
    readOnlyInput: bool
}

private func keepImageComputeBuffer(device: Gpu.IDevice, buffers: *Array!{ImageComputeBuffer}, size: u64,
                                   data: [..] const u8 = [], usage: Gpu.BufferUsage = .Storage | .CopySource)->ImageComputeBuffer fail
    where ends buffers
{
    let buffer = try createImageComputeBuffer(device, size, data, usage)
    buffers.add(buffer)
    return buffer
}

private func releaseImageComputeBuffers(device: Gpu.IDevice, buffers: [..] const ImageComputeBuffer)
{
    for buffer in buffers
    {
        releaseImageComputeBuffer(device, deref buffer)
    }
}

private func recordImagePasses(source: *const Image, passes: [..] const ImageComputePass, storage: ImagePassStorage,
                                device: Gpu.IDevice, compute: *Gpu.ComputeContext, tracker: *Gpu.ComputeResourceTracker,
                                commands: *Gpu.CommandList, buffers: *Array!{ImageComputeBuffer})
    ->struct { buffer: ImageComputeBuffer, tableBytes: u64 } fail
    where ends buffers
    where ends tracker
    where ends commands.commands
    where ends commands.barrierData
    where commands.commands apart from passes
    where commands.barrierData apart from passes
    where buffers apart from passes
    where tracker apart from passes
{
    var latest = storage.input
    var next = 1
    var width = source.width
    var height = source.height
    var tableBytes: u64
    if storage.readOnlyInput and passes.count != 0 and passes[0].kind == .ColorTable
    {
        // A leading in-place color operation needs a private writable copy.
        let target = storage.writable[next]
        commands.barrier(Gpu.Barrier.ofBuffer(storage.input.handle, .AnyRead, .CopySource))
        commands.barrier(Gpu.Barrier.ofBuffer(target.handle, .AnyRead, .CopyDest))
        commands.copyBuffer(storage.input.handle, 0, target.handle, 0, source.byteCount)
        commands.barrier(Gpu.Barrier.ofBuffer(storage.input.handle, .CopySource, .AnyRead))
        commands.barrier(Gpu.Barrier.ofBuffer(target.handle, .CopyDest, .AnyRead))
        latest = target
        next ^= 1
    }
    for ref pass in passes
    {
        if pass.kind == .ColorTable
        {
            let data = Slice.asBytes(pass.table)
            let binding = try keepImageComputeBuffer(device, buffers, data.count, data)
            tableBytes += data.count
            tracker.transition(commands, [Gpu.ComputeAccess.read(binding.handle), Gpu.ComputeAccess.write(latest.handle)])
            try recordColorTableGpu(commands, compute, latest.descriptor, binding.descriptor, cast(u32, width), cast(u32, height))
            continue
        }

        let target = storage.writable[next]
        if pass.kind == .WeightedResize
        {
            let resize = WeightedResizePass{sourceWidth: width, sourceHeight: height, width: pass.map.width, height: pass.map.height,
                                            region: {width: pass.map.width, height: pass.map.height}, mode: pass.mode,
                                            bytePixels: true, straightAlpha: true}
            tableBytes += try recordWeightedResizeGpu(commands, compute, tracker, device,
                                                      buffers, latest, target, resize)
            width  = pass.map.width
            height = pass.map.height
        }
        else if pass.kind == .Grayscale
        {
            let table = try uploadByteGrayscaleTable(device, pass.grayAmount)
            if table.handle.id
            {
                buffers.add(table)
                tableBytes += ByteGrayscaleTableBytes
            }
            tracker.transition(commands, [Gpu.ComputeAccess.read(latest.handle), Gpu.ComputeAccess.read(table.handle),
                                           Gpu.ComputeAccess.write(target.handle)])
            try recordByteGrayscaleGpu(commands, compute, latest.descriptor, target.descriptor, table.descriptor,
                                       source.pixelFormat, cast(u32, width), cast(u32, height))
        }
        else
        {
            tracker.transition(commands, [Gpu.ComputeAccess.read(latest.handle), Gpu.ComputeAccess.write(target.handle)])
            if pass.kind == .Map
            {
                let map = pass.map
                let outputBytes = cast(u64, map.width) * cast(u64, map.height) * source.bytesPerPixel
                try recordImageMap(commands, compute, latest, target, map, width, height, source.bytesPerPixel, outputBytes)
                width  = map.width
                height = map.height
            }
            else
            {
                try recordByteKernelGpu(commands, compute, latest.descriptor, target.descriptor, pass.kernel, width, height)
            }
        }
        latest = target
        next ^= 1
    }
    return {latest, tableBytes}
}

private func recordPairOutput(commands: *Gpu.CommandList, tracker: *Gpu.ComputeResourceTracker,
                              source, readback: Gpu.BufferHandle, offset, size: u64)
    where ends commands.commands
    where ends commands.barrierData
    where ends tracker
{
    tracker.restore(commands)
    commands.barrier(Gpu.Barrier.ofBuffer(source, .AnyRead, .CopySource))
    commands.copyBuffer(source, 0, readback, offset, size)
    commands.barrier(Gpu.Barrier.ofBuffer(source, .CopySource, .AnyRead))
}

internal func observeImageCommands(device: Gpu.IDevice, commands: *const Gpu.CommandList, trace: bool)
    ->struct { barriers, copies, memory: u64 }
{
    var result: #returntype
    if trace
    {
        let memory = device.memoryStatus()
        for heap in memory.heaps[until memory.heapCount]
        {
            result.memory += heap.usage
        }
        for command in commands.commands
        {
            switch command.kind
            {
            case .Barrier:    result.barriers += 1
            case .CopyBuffer: result.copies += 1
            default: break
            }
        }
    }
    return result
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

        let plan = try planImagePasses(me, passes, device, false)
        let bytes = .byteCount
        var buffers: Array!{ImageComputeBuffer}
        defer releaseImageComputeBuffers(device, buffers.toSlice())
        let inputBytes = (bytes + 3) & ~3_u64
        let pixels     = .pixels.toSlice()
        let fullWords  = bytes & ~3_u64
        let input      = try keepImageComputeBuffer(device, ref buffers, plan.slots.capacity[0], pixels[until fullWords])
        var uploadCount = fullWords ? 1_u32 : 0_u32
        if fullWords < bytes
        {
            var tail: [4] u8
            Slice.copy(tail[until bytes - fullWords], pixels[fullWords to])
            try device.writeBuffer(input.handle, fullWords, tail)
            uploadCount += 1
        }

        var writable: [2] ImageComputeBuffer
        writable[0] = input
        if plan.slots.capacity[1] != 0
        {
            writable[1] = try keepImageComputeBuffer(device, ref buffers, plan.slots.capacity[1])
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        var tracker: Gpu.ComputeResourceTracker
        var commands: Gpu.CommandList
        let result = try recordImagePasses(me, passes, ImagePassStorage{input, writable, false}, device,
                                             ref compute, ref tracker, ref commands, ref buffers)
        let latest = result.buffer
        let width  = plan.width
        let height = plan.height
        let outputBytes = plan.outputBytes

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
                let tieBinding = try keepImageComputeBuffer(device, ref buffers, tieData.count, tieData)
                var counters: [ByteHistogramCounterCount] u32
                let counterData = Slice.asBytes(counters)
                let stats = try keepImageComputeBuffer(device, ref buffers, counterData.count, counterData)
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

        let observed = observeImageCommands(device, ref commands, trace)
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

        return {image: #move image, histogram: #move histogram, imageUploads: uploadCount, uploadedImageBytes: inputBytes,
                uploadedTableBytes: result.tableBytes, uploadedHistogramStateBytes: histogramStateBytes,
                downloadedBytes: storageBytes, downloadedHistogramBytes: histogramBytes,
                computeStats: compute.stats(), barriers: observed.barriers, copies: observed.copies,
                deviceMemoryBytes: observed.memory}
    }

    internal mtd const executeImagePassPairGpu(first, second: [..] const ImageComputePass, device: Gpu.IDevice,
                                              trace = false, join: maybe *const ImageGraphJoin = null,
                                              shared: [..] const ImageComputePass = [])->ImageBatchPairReadback fail
    {
        try .checkPixelMapCompute()
        let prefix = try planImagePasses(me, shared, device, false)
        let branchInput = Image.describe(prefix.width, prefix.height, .pixelFormat, .alphaMode)
        let left  = try planImagePasses(ref branchInput, first, device, true)
        let right = try planImagePasses(ref branchInput, second, device, true)
        let inputBytes = (.byteCount + 3) & ~3_u64
        let leftBytes  = (left.outputBytes + 3) & ~3_u64
        let rightBytes = (right.outputBytes + 3) & ~3_u64
        let download   = join ? leftBytes : leftBytes + rightBytes
        var region: ImageMixRegion
        var mode = Image.MixMode.Copy
        if let composition = join
        {
            region = clipImageMix(left.width, left.height, right.width, right.height, composition.x, composition.y)
            mode = composition.mode
            if mode == .SourceOver and (left.width > 8 * 65535 or left.height > 8 * 65535)
            {
                fail ImageProcessingError{"GPU SourceOver in an image graph exceeds the supported extent"}
            }
        }
        let mix = region.width != 0
        let lastLeftSlot = left.slots.nextIndex ^ 1

        var buffers: Array!{ImageComputeBuffer}
        defer releaseImageComputeBuffers(device, buffers.toSlice())
        var input: ImageComputeBuffer
        if inputBytes == .byteCount
        {
            input = try keepImageComputeBuffer(device, ref buffers, prefix.slots.capacity[0], .pixels.toSlice())
        }
        else
        {
            var padded: Array!{u8}
            padded.resize(inputBytes)
            Slice.copy(padded.toSlice()[until .byteCount], .pixels.toSlice())
            input = try keepImageComputeBuffer(device, ref buffers, prefix.slots.capacity[0], padded.toSlice())
        }
        var prefixSlots: [2] ImageComputeBuffer
        prefixSlots[0] = input
        if prefix.slots.capacity[1]
        {
            prefixSlots[1] = try keepImageComputeBuffer(device, ref buffers, prefix.slots.capacity[1])
        }

        var leftSlots, rightSlots: [2] ImageComputeBuffer
        for slot in 2
        {
            let leftCapacity = left.slots.capacity[slot]
            let rightCapacity = right.slots.capacity[slot]
            let usage = Gpu.BufferUsage.Storage | .CopySource | .CopyDest
            if mix and slot == lastLeftSlot and leftCapacity and rightCapacity
            {
                // The join reads the last result of each branch simultaneously.
                // Keep the left result alive and reuse the other slot as usual.
                leftSlots[slot] = try keepImageComputeBuffer(device, ref buffers, leftCapacity, usage: usage)
                rightSlots[slot] = try keepImageComputeBuffer(device, ref buffers, rightCapacity, usage: usage)
            }
            else
            {
                let capacity = Math.max(leftCapacity, rightCapacity)
                if capacity
                {
                    leftSlots[slot] = try keepImageComputeBuffer(device, ref buffers, capacity, usage: usage)
                    rightSlots[slot] = leftSlots[slot]
                }
            }
        }

        let readback = try device.createBuffer({size: download, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        var tracker: Gpu.ComputeResourceTracker
        var commands: Gpu.CommandList

        let sharedResult = try recordImagePasses(me, shared, ImagePassStorage{input, prefixSlots, false},
                                                 device, ref compute, ref tracker, ref commands, ref buffers)
        // The prefix's output stays immutable until both consumers finish. A
        // leading color pass may issue a raw copy from that output.
        tracker.restore(ref commands)
        let firstResult = try recordImagePasses(ref branchInput, first, ImagePassStorage{sharedResult.buffer, leftSlots, true},
                                                device, ref compute, ref tracker, ref commands, ref buffers)
        if not mix
        {
            recordPairOutput(ref commands, ref tracker, firstResult.buffer.handle, readback, 0, leftBytes)
        }
        else
        {
            // A leading color adjustment on the right copies the shared input
            // using a raw buffer barrier before its first compute dispatch.
            tracker.restore(ref commands)
        }
        let secondResult = try recordImagePasses(ref branchInput, second, ImagePassStorage{sharedResult.buffer, rightSlots, true},
                                                 device, ref compute, ref tracker, ref commands, ref buffers)
        if mix
        {
            let target = try keepImageComputeBuffer(device, ref buffers, leftBytes)
            tracker.transition(ref commands, [Gpu.ComputeAccess.read(firstResult.buffer.handle),
                                               Gpu.ComputeAccess.read(secondResult.buffer.handle),
                                               Gpu.ComputeAccess.write(target.handle)])
            if mode == .SourceOver
            {
                try recordSourceOverGpu(ref commands, ref compute, firstResult.buffer, secondResult.buffer,
                                        target, region, left.width, left.height, right.width, .alphaMode)
            }
            else
            {
                try recordPackedMixCopyGpu(ref commands, ref compute, firstResult.buffer, secondResult.buffer,
                                           target, region, left.width, right.width, .bytesPerPixel, left.outputBytes)
            }
            recordPairOutput(ref commands, ref tracker, target.handle, readback, 0, leftBytes)
        }
        else if not join
        {
            recordPairOutput(ref commands, ref tracker, secondResult.buffer.handle, readback, leftBytes, rightBytes)
        }
        else
        {
            tracker.restore(ref commands)
        }
        let observed = observeImageCommands(device, ref commands, trace)

        try device.wait(try device.submit({lists: [ref commands]}))
        try device.invalidateBuffer(readback, 0, download)
        let mapped = try device.mapBuffer(readback)
        if mapped.count < download
        {
            fail ImageProcessingError{"The paired image readback is incomplete"}
        }
        var leftImage = .createSimilar(left.width, left.height)
        Slice.copy(leftImage.pixels.toSlice(), mapped[until left.outputBytes])
        leftImage.metadata = .metadata

        var rightImage: Image
        if not join
        {
            rightImage = .createSimilar(right.width, right.height)
            Slice.copy(rightImage.pixels.toSlice(), mapped[leftBytes until leftBytes + right.outputBytes])
            rightImage.metadata = .metadata
        }

        return {first: #move leftImage, second: #move rightImage,
                uploadedBytes: inputBytes + sharedResult.tableBytes + firstResult.tableBytes + secondResult.tableBytes, downloadedBytes: download,
                computeStats: compute.stats(), barriers: observed.barriers, copies: observed.copies,
                deviceMemoryBytes: observed.memory}
    }
}
