#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

// Fits texture blocks with compute shaders on a borrowed device.
//
// Open it once for a series of images. It keeps its pipelines and reuses buffers for images that
// fit while memory permits. Use the encoder and its device from one thread
// at a time. Close the encoder before the device.
// [[Pixel.CompressedTextureSource.encode]] is the encoder of the CPU, which searches more modes for BC7.
#[Swag.Opaque, Swag.NoCopy]
public struct GpuTextureEncoder
{
    device:  maybe Gpu.IDevice
    compute: Gpu.ComputeContext
    buffers: [2] BlockBuffers
    fits:    ImageComputeBuffer
}

public impl GpuTextureEncoder
{
    // Returns a number that changes with the BC7 shader, to tell apart the blocks kept from two of their versions.
    func identity()->u64 => Hash.xxHash64(Slice.asBytes(Swag.shaderOf(fitBlock).words))

    // Borrows `device` until [[Pixel.GpuTextureEncoder.close]].
    //
    // Fails when the encoder is already open or the device has no compute pipelines.
    mtd open(device: Gpu.IDevice) fail
        where me keeps device
    {
        try .compute.open(device)
        .device = device
    }

    // Releases the pipelines and buffers. An encoder that is not open is left as it is.
    mtd close()
    {
        if let device = .device
        {
            .buffers[0].release(device)
            .buffers[1].release(device)
            if .fits.handle.id
            {
                releaseImageComputeBuffer(device, .fits)
                .fits = {}
            }
        }

        .compute.close()
        .device = null
    }

    // Encodes red as unsigned BC4 and waits for the owned, top-first blocks.
    // Converts to RGBA8 and repeats edge texels as [[Pixel.CompressedTextureSource.encode]] does.
    // Fails for a closed encoder, an empty image or a device limit exceeded.
    mtd encodeBc4(image: Image)->CompressedTextureSource fail
        where waits
    {
        return try .encodeLevel(image, .BC4)
    }

    // Encodes red and green as unsigned BC5 with the same conversion, order and failures as
    // [[Pixel.GpuTextureEncoder.encodeBc4]]. The returned blocks match [[Pixel.CompressedTextureSource.encode]].
    mtd encodeBc5(image: Image)->CompressedTextureSource fail
        where waits
    {
        return try .encodeLevel(image, .BC5)
    }

    // Encodes red and green as BC5 followed by blue as BC4 in one dispatch and waits for both planes.
    // Returns the same owned bytes as [[Pixel.CompressedTextureSource.encodeNormalPlanes]], with the
    // same conversion, order and failures as [[Pixel.GpuTextureEncoder.encodeBc4]].
    mtd encodeNormalPlanes(image: Image)->Array!{u8} fail
        where waits
    {
        var result: #returntype
        try .encodeInto(image, .BC5, true, ref result)
        return result
    }

    // Encodes `image` as BC7 blocks, the first row of blocks at the top, and waits for the result.
    //
    // Blocks use modes 1, 3, 5, 6 and 7, with separate alpha or two color subsets when they reduce error.
    // Their quality can differ from [[Pixel.CompressedTextureSource.encode]], which uses a different search.
    // A block whose texels are all opaque keeps alpha 255. The image is read as RGBA8, converted first when it
    // has another format. Texels past an edge
    // that is not a multiple of four repeat the last column or row. An empty image fails with
    // [[Core.Errors.InvalidFormatError]], and one that exceeds a limit of the device fails before any work is submitted.
    mtd encodeBc7(image: Image)->CompressedTextureSource fail
        where waits
    {
        return try .encodeLevel(image, .BC7)
    }
}

private struct BlockBuffers
{
    input, output: ImageComputeBuffer
    readback:      Gpu.BufferHandle
    inputBytes:    u64
    outputBytes:   u64
    ticket:        Gpu.SubmitTicket
    pending:       u64
}

private impl BlockBuffers
{
    mtd release(device: Gpu.IDevice)
    {
        if .readback.id
        {
            if .pending
            {
                catch device.wait(.ticket)
            }

            device.destroyBuffer(.readback)
            releaseImageComputeBuffer(device, .output)
            releaseImageComputeBuffer(device, .input)
            deref me = {}
        }
    }

    mtd finished(device: Gpu.IDevice)->[..] const u8 fail
        where waits
        where result from device
    {
        try device.wait(.ticket)
        let size = .pending
        .pending = 0
        try device.invalidateBuffer(.readback, 0, size)
        let mapped = try device.mapBuffer(.readback)
        return mapped[until size]
    }

    mtd prepare(device: Gpu.IDevice, pixels: [..] const u8, inputSize, size, width, channels: u64, sourceFormat: PixelFormat, packed = false) fail
    {
        // A slot must be collected before the caller overwrites its input.
        Swag.assert(.pending == 0)
        if .inputBytes < inputSize or .outputBytes < size
        {
            .release(device)
            let handle = try device.createBuffer({size: inputSize, usage: .Storage, memory: .Upload}, [])
            defer #fail device.destroyBuffer(handle)
            let descriptor = try device.createBufferDescriptor(handle, 0, inputSize)
            defer #fail device.destroyDescriptor(descriptor)
            let output = try createImageComputeBuffer(device, size)
            defer #fail releaseImageComputeBuffer(device, output)
            let readback = try device.createBuffer({size: size, usage: .CopyDest, memory: .Readback}, [])
            deref me = {{handle, descriptor}, output, readback, inputSize, size}
        }

        let mapped = try device.mapBuffer(.input.handle)
        let target = mapped[until inputSize]
        if packed or channels == 4 or (sourceFormat == .Gray8 and pixels.count == inputSize)
        {
            Slice.copy(target, pixels)
        }
        else if sourceFormat == .Gray8
        {
            let pitch = (width + 3) & ~3_u64
            for y in inputSize / pitch
            {
                let row = pixels[y * width until (y + 1) * width]
                Slice.copy(target[y * pitch until y * pitch + width], row)
                for x in width until pitch
                {
                    target[y * pitch + x] = row[width - 1]
                }
            }
        }
        else if sourceFormat == .RGB8
        {
            switch channels
            {
            case 1:  packChannelRows!{1, 3}(pixels, target, width)
            case 2:  packChannelRows!{2, 3}(pixels, target, width)
            default: packChannelRows!{3, 3}(pixels, target, width)
            }
        }
        else
        {
            switch channels
            {
            case 1:  packChannelRows!{1}(pixels, target, width)
            case 2:  packChannelRows!{2}(pixels, target, width)
            default: packChannelRows!{3}(pixels, target, width)
            }
        }

        try device.flushBuffer(.input.handle, 0, inputSize)
    }
}

impl GpuTextureEncoder
{
    private mtd encodeLevel(image: Image, format: CompressedTextureFormat)->CompressedTextureSource fail
        where waits
    {
        var result = CompressedTextureSource.encodedLevel(image, format)
        try .encodeInto(image, format, false, ref result.blocks)
        return result
    }

    // Prepare the next upload while the caller waits for this slot and
    // copies its previous result. Join before submitting the new band.
    private mtd exchangeBand(index: u64, data: [..] const u8, output, staged: [..] u8, start, width: u64, rgb: bool, channels: u64) fail
        where lends output
        where lends staged
        where waits
    {
        if not .device
        {
            fail ImageProcessingError{"the texture encoder must be open before it encodes"}
        }

        let device: Gpu.IDevice = .device
        var jobs: Swag.TaskGroup
        jobs.spawn(func|data, staged, width, rgb, channels|()
        {
            packColorBand(data, staged, width, rgb, channels)
        })

        let previous = try .buffers[index & 1].finished(device)
        copyBand(previous, output[start until start + previous.count])
    }

    private mtd encodeInto(image: Image, format: CompressedTextureFormat, blue: bool, bytes: *Array!{u8}) fail
        where waits
    {
        if not .device
        {
            fail ImageProcessingError{"the texture encoder must be open before it encodes"}
        }

        let device:    Gpu.IDevice = .device
        let size       = try compressedBlockByteCount(format, image.width, image.height)
        let outputSize = blue ? size + size / 2 : size
        var converted: Image
        var source     = ref image
        let direct     = (image.pixelFormat == .RGB8 and format != .BC7) or (image.pixelFormat == .Gray8 and format == .BC4)
        if image.pixelFormat != .RGBA8 and not direct
        {
            converted = image.convertedSamplesTo(.RGBA8)
            source    = ref converted
        }

        let pixels   = source.pixels.toSlice()
        let limit    = device.features().maxStorageBufferBytes
        let channels = format == .BC7 ? 4_u64 : blue ? 3_u64 : format == .BC5 ? 2_u64 : 1_u64

        // For complete RGBA rows the GPU can extract all three planes from one vector load per row.
        let packedNormals = blue and source.pixelFormat == .RGBA8 and image.width % 4 == 0 and pixels.count <= limit
        let inputSize     = channels == 4 or packedNormals ? pixels.count : ((cast(u64, image.width) + 3) / 4) * 4 * cast(u64, image.height) * channels
        if inputSize > limit or outputSize > limit
        {
            fail ImageProcessingError{"the image exceeds the storage buffers of the device"}
        }

        defer #fail
        {
            .buffers[0].release(device)
            .buffers[1].release(device)
        }

        // Overlap host packing and readback with compute on large color inputs.
        // A band starts on a block boundary. Only the last one may repeat rows.
        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        let rows   = (height + 3) / 4
        let split  = channels <= 2 and
                     source.pixelFormat != .Gray8 and
                     width * height >= 1024 * 1024 and
                     rows >= 4
        // A two-channel band uploads twice as many bytes per texel.
        // Keep enough work in each submission to amortize the queue cost.
        const MinBandSamples = 2_u64 * 1024 * 1024
        let preferred = Math.max(width * height * channels / MinBandSamples, 2)
        let requested = #gettag("Pixel.ChannelBands", u32, 0)
        let bands     = requested == 0 ? preferred : cast(u64, requested)
        let band      = split ? (rows + bands - 1) / bands : rows
        let count     = (rows + band - 1) / band
        var result: Array!{u8}
        if split
        {
            #[Swag.Trusted("All output bands are copied before the level is returned")]
            {
                result.resizeUninitialized(outputSize)
            }
        }

        for index in count
        {
            let first = index * band * 4
            let last  = Math.min(first + band * 4, height)
            let lines = last - first
            let data  = pixels[(height - last) * cast(u64, source.rowStride) until (height - first) * cast(u64, source.rowStride)]
            let slot  = ref .buffers[index & 1]
            let size  = outputSize / rows * ((lines + 3) / 4)
            let uploadSize = inputSize / height * lines

            // Stage in the unfilled suffix of the result. The previous
            // band and the current band both have their results pending.
            // Each full input band takes twice its compressed size. A short
            // final upload fits in those two pending output ranges. With only
            // one or two bands the first upload may need to go directly.
            if split and uploadSize <= outputSize and (channels == 1 or slot.pending != 0)
            {
                let storage = Swag.splitAt(result.toSlice(), outputSize - uploadSize)
                let staged  = storage.after
                let rgb     = source.pixelFormat == .RGB8
                if slot.pending != 0
                {
                    let start = (index - 2) * band * (outputSize / rows)
                    try .exchangeBand(index, data, storage.before, storage.after, start, width, rgb, channels)
                }
                else
                {
                    packColorBand(data, staged, width, rgb, channels)
                }

                try slot.prepare(device, staged, uploadSize, size, width, channels, source.pixelFormat, true)
            }
            else
            {
                try slot.prepare(device, data, uploadSize, size, width, packedNormals ? 4 : channels, source.pixelFormat)
            }
            try .submitBand(device, slot, cast(u32, width), cast(u32, lines), size, format, packedNormals, channels)
        }

        if split
        {
            for index in count - Math.min(count, 2) until count
            {
                let start = index * band * (outputSize / rows)
                let sourceBytes = try .buffers[index & 1].finished(device)
                copyBand(sourceBytes, result.toSlice()[start until start + sourceBytes.count])
            }

            deref bytes = #move result
        }
        else
        {
            bytes.add(try .buffers[0].finished(device))
        }

        if .buffers[0].inputBytes + .buffers[0].outputBytes + .buffers[1].inputBytes + .buffers[1].outputBytes > Hardware.freeMemoryShare(0, 64)
        {
            .buffers[0].release(device)
            .buffers[1].release(device)
        }
    }

    private mtd submitBand(device: Gpu.IDevice, slot: *BlockBuffers, width, height: u32, outputSize: u64, format: CompressedTextureFormat, packedNormals: bool, channels: u64) fail
    {
        let input    = slot.input
        let output   = slot.output
        let readback = slot.readback

        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .AnyRead, .ShaderWrite))
        let columns = (width + 3) / 4
        let rows    = (height + 3) / 4
        if format == .BC7
        {
            let push = BlockPush{try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                 try Gpu.Canvas.Elements!{u32}.fromDescriptor(output.descriptor),
                                 width,
                                 height}
            try .compute.dispatch(ref commands, fitBlock, push, columns, rows)
        }
        else
        {
            // Upload the exact CPU scores once. Both tables pack two 16-bit scores per word.
            let tables = TextureBlocks.bc4Fits()
            if not .fits.handle.id
            {
                let data = Slice.asBytes(Slice.ofValue(tables))
                .fits = try createImageComputeBuffer(device, data.count, data, .Storage)
            }

            let fits  = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(.fits.descriptor)
            let inner = cast(u32, tables.whole.count)
            let blocks = try Gpu.Canvas.Elements!{U32x2}.fromDescriptor(output.descriptor)
            if packedNormals
            {
                let rgba   = try Gpu.Canvas.ConstElements!{U32x4}.fromDescriptor(input.descriptor)
                let params = NormalPush{rgba, blocks, width, height, fits, inner}
                try .compute.dispatch(ref commands, fitNormals, params, columns, rows)
            }
            else
            {
                let source = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
                let params = ChannelPush{source, blocks, width, height, fits, inner, cast(u32, channels)}
                try .compute.dispatch(ref commands, fitChannels, params, columns, rows, params.channels)
            }
        }

        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(output.handle, 0, readback, 0, outputSize)
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .CopySource, .AnyRead))

        // The compute queue lets a device that also draws go on with its frame.
        let lists: [1] *const Gpu.CommandList = [ref commands]
        slot.ticket  = try device.submit({queue: .Compute, lists: lists})
        slot.pending = outputSize
    }
}

private struct BlockPush
{
    source:      Gpu.Canvas.ConstElements!{u32}
    destination: Gpu.Canvas.Elements!{u32}
    width:       u32
    height:      u32
}

private const Mode6Weights: [16] s32 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]
private const Mode5Weights: [4] s32  = [0, 21, 43, 64]
private const Mode1Weights: [8] s32  = [0, 9, 18, 27, 37, 46, 55, 64]

// Spend more partition fits on blocks whose single-line error suggests more detail.
private const PartitionCandidates = 32_u32
private const DetailedBlockError  = 10000_s32

private const FitGroupSide  = 8_u32
private const FitGroupLanes = FitGroupSide * FitGroupSide

// Four partition IDs per word keep the shortlist at 2 KiB. Only the owning lane reads
// its column, including in partial workgroups.
private groupshared var PartitionList: [(PartitionCandidates / 4) * FitGroupLanes] u32

// Each lane owns its column; texel-major order keeps lanes contiguous in shared memory.
private groupshared var BlockTexels: [16 * FitGroupLanes] u32

private func unpackBc7Texel(pixel: u32)->S32x4
{
    return cast(S32x4, [cast(s32, pixel & 255), cast(s32, (pixel >> 8) & 255), cast(s32, (pixel >> 16) & 255), cast(s32, pixel >> 24)])
}

private func readBlockTexel(index: u32)->S32x4 => unpackBc7Texel(BlockTexels[index])

// Store the subset mask and its second anchor together without 64-bit shader arithmetic.
private const GpuPartitions = gpuPartitions()

#[Swag.ConstExpr]
private func gpuPartitions()->[64] u32
{
    var result: #returntype
    for partition in 64
    {
        result[partition] = cast(u32, TextureBlocks.Bc7PartitionMasks[partition]) |
                            (cast(u32, TextureBlocks.bc7Anchor(partition, 1)) << 16)
    }

    return result
}

private func squaredError(delta: S32x4)->s32 => delta.x * delta.x + delta.y * delta.y + delta.z * delta.z + delta.w * delta.w

// Four low bits hold any BC7 index. RGBA8 squared error needs at most 18 bits.
// Taking the minimum keeps the first entry on ties and writes the index only once.
private func paletteRank(distance: s32, entry: u32)->s32 => (distance << 4) | cast(s32, entry)

// A mismatched low bit costs exactly one squared unit. Select the majority
// parity, preferring even on a tie, then round mismatches toward the lower code.
private func quantizeEnd(value: S32x4, parity: s32)->S32x4
{
    var bit = parity
    if bit < 0
    {
        let bits = value & 1
        bit = bits.x + bits.y + bits.z + bits.w > 2 ? 1 : 0
    }

    return (Swag.max(value - bit, 0) & ~1) | bit
}

private struct PartitionEnd
{
    value: S32x4
    bit:   u32
}

// Consecutive codes of one parity are two steps apart. Subtract the parity offset
// and the replicated high bits, then round halfway samples down. The exhaustive
// GPU encoder test checks every byte for shifts 0, 1 and 2 (modes 3, 1 and 7).
internal func nearestParityValue(value, bit, shift: s32)->s32
{
    let relative = Swag.max(value - (bit << shift), 0)
    let bias     = (1 << shift) - 1
    let pair     = (relative + bias - (relative >> (8 - shift))) >> (shift + 1)
    let code     = (pair << 1) | bit
    return (code << shift) | (code >> (8 - 2 * shift))
}

// Pick a shared endpoint parity by actual expanded RGB or RGBA error.
private func quantizePartitionEnd(value: S32x4, alpha: bool)->PartitionEnd
{
    // Mode 3 uses eight-bit RGB after expansion. Alpha is implicit.
    if not alpha
    {
        let bits = value & 1
        let bit  = bits.x + bits.y + bits.z > 1 ? 1_s32 : 0_s32
        var rgb  = quantizeEnd(value, bit)
        rgb.w = 255
        return PartitionEnd{rgb, cast(u32, bit)}
    }

    var bestError = 0x7FFFFFFF_s32
    var result: PartitionEnd
    for bit in 2_s32
    {
        var decoded: S32x4
        var error = 0_s32
        for channel in 4_u32
        {
            decoded[channel] = nearestParityValue(value[channel], bit, 2)
            let delta = value[channel] - decoded[channel]
            error += delta * delta
        }

        if error < bestError
        {
            bestError    = error
            result.value = decoded
            result.bit   = cast(u32, bit)
        }
    }

    return result
}

// Mode 1 shares one parity across both RGB endpoints of each subset.
private func quantizeMode1End(value: S32x4, bit: s32)->S32x4
{
    var result: S32x4 = [0, 0, 0, 255]
    for channel in 3_u32
    {
        result[channel] = nearestParityValue(value[channel], bit, 1)
    }

    return result
}

// Compute 16 * numerator / determinant without overflowing a 32-bit product.
private func fitEndpoint(numerator, determinant: s32)->s32
{
    if numerator <= 0
    {
        return 0
    }

    let whole = numerator / determinant
    if whole >= 16
    {
        return 255
    }

    return Swag.min(whole * 16 + ((numerator % determinant) * 16 + determinant / 2) / determinant, 255)
}

// The words of a block, filled from the first bit.
private struct BlockWriter
{
    words:    [4] u32
    position: u32
}

private impl BlockWriter
{
    mtd mode6Endpoints(low, high: S32x4)
    {
        .put(64, 7)
        for channel in 4_u32
        {
            .put(cast(u32, low[channel] >> 1), 7)
            .put(cast(u32, high[channel] >> 1), 7)
        }

        .put(cast(u32, low.x & 1), 1)
        .put(cast(u32, high.x & 1), 1)
    }

    mtd put(value, count: u32)
    {
        let word  = .position / 32
        let shift = .position % 32
        .words[word] |= value << shift
        if shift + count > 32
        {
            .words[word + 1] |= value >> (32 - shift)
        }

        .position += count
    }
}

// Fits one BC7 block per invocation. The words that it reads are RGBA8, the bottom row first. The blocks that it writes
// are packed little endian, the top row first, and repeat the texels of the edge.
#[Swag.Shader.Compute(FitGroupSide, FitGroupSide)]
private func fitBlock(push: BlockPush)
{
    let at          = Swag.Shader.globalInvocationId().xy
    let lane        = Swag.Shader.localInvocationIndex()
    let size: U32x2 = [push.width, push.height]
    let grid        = (size + 3) / 4
    if Swag.vecAny(at >= grid)
    {
        return
    }

    let pixels         = push.source.items()
    var minimum: S32x4 = [255, 255, 255, 255]
    var maximum: S32x4 = [0, 0, 0, 0]
    for i in 16_u32
    {
        let corner: U32x2 = [i % 4, i / 4]
        let point         = Swag.min(at * 4 + corner, size - 1)
        let pixel         = pixels[(push.height - 1 - point.y) * push.width + point.x]
        BlockTexels[i * FitGroupLanes + lane] = pixel
        minimum = Swag.min(minimum, readBlockTexel(i * FitGroupLanes + lane))
        maximum = Swag.max(maximum, readBlockTexel(i * FitGroupLanes + lane))
    }

    let parity = minimum.w == 255 ? 1_s32 : maximum.w == 0 ? 0_s32 : -1_s32

    // A constant block has one quantized endpoint, zero indices and no alpha variation.
    // Its error is at most 16 * 4, below the partition search threshold.
    if not Swag.vecAny(maximum != minimum)
    {
        let endpoint = quantizeEnd(minimum, parity)
        var solid: BlockWriter
        solid.mode6Endpoints(endpoint, endpoint)
        let output = push.destination.items()
        let offset = (at.y * grid.x + at.x) * 4
        for word in 4_u32
        {
            output[offset + word] = solid.words[word]
        }

        return
    }

    // Fit to the extreme texels along the channel that varies the most.
    let spread = maximum - minimum
    var axis   = 0_u32
    for channel in 1_u32 until 4
    {
        if spread[channel] > spread[axis]
        {
            axis = channel
        }
    }

    var low  = readBlockTexel(lane)
    var high = low
    for i in 1_u32 until 16
    {
        if readBlockTexel(i * FitGroupLanes + lane)[axis] < low[axis]
        {
            low = readBlockTexel(i * FitGroupLanes + lane)
        }

        if readBlockTexel(i * FitGroupLanes + lane)[axis] > high[axis]
        {
            high = readBlockTexel(i * FitGroupLanes + lane)
        }
    }

    low  = quantizeEnd(low, parity)
    high = quantizeEnd(high, parity)

    // Fit a second starting line along the block's dominant covariance direction.
    var mean: S32x4
    for i in 16_u32
    {
        mean += readBlockTexel(i * FitGroupLanes + lane)
    }

    mean /= 16
    var covariance: [4] S32x4
    for i in 16_u32
    {
        let centered = readBlockTexel(i * FitGroupLanes + lane) - mean
        for channel in 4_u32
        {
            covariance[channel] += centered * centered[channel]
        }
    }

    var direction: S32x4
    direction[axis] = 128
    for _ in 4_u32
    {
        var next: S32x4
        for channel in 4_u32
        {
            next += (covariance[channel] / 64) * direction[channel]
        }

        var largest = 0_s32
        for channel in 4_u32
        {
            largest = Swag.max(largest, Swag.max(next[channel], -next[channel]))
        }

        if largest == 0
        {
            break
        }

        direction = next / Swag.max((largest + 127) / 128, 1)
    }

    var norm = 0_s32
    for channel in 4_u32
    {
        norm += direction[channel] * direction[channel]
    }

    var principalLow  = low
    var principalHigh = high
    if norm > 0
    {
        var firstProjection = 0x7FFFFFFF_s32
        var lastProjection  = -0x7FFFFFFF_s32
        for i in 16_u32
        {
            let centered   = readBlockTexel(i * FitGroupLanes + lane) - mean
            var projection = 0_s32
            for channel in 4_u32
            {
                projection += centered[channel] * direction[channel]
            }

            firstProjection = Swag.min(firstProjection, projection)
            lastProjection  = Swag.max(lastProjection, projection)
        }

        principalLow  = quantizeEnd(Swag.min(Swag.max(mean + direction * firstProjection / norm, 0), 255), parity)
        principalHigh = quantizeEnd(Swag.min(Swag.max(mean + direction * lastProjection / norm, 0), 255), parity)
    }

    var indices, bestIndices: [16] u32
    var bestLow   = low
    var bestHigh  = high
    var bestError = 0x7FFFFFFF_s32

    // Keep the best quantized line from either seed and its least-squares refinements.
    for seed in 2_u32
    {
        if seed == 1
        {
            low  = principalLow
            high = principalHigh
        }

        var seedError = 0x7FFFFFFF_s32
        for iteration in 3_u32
        {
            var palette: [16] S32x4
            for i in 16_u32
            {
                let weight = Mode6Weights[i]
                palette[i] = (low * (64 - weight) + high * weight + 32) >> 6
            }

            var candidate: [16] u32
            var error = 0_s32
            for i in 16_u32
            {
                let texel = readBlockTexel(i * FitGroupLanes + lane)
                var best  = 0x7FFFFFFF_s32
                for entry in 16_u32
                {
                    best = Swag.min(best, paletteRank(squaredError(texel - palette[entry]), entry))
                }

                candidate[i] = cast(u32, best & 15)
                error        += best >> 4
            }

            if error >= seedError
            {
                break
            }

            seedError = error
            indices   = candidate
            if error < bestError
            {
                bestError   = error
                bestLow     = low
                bestHigh    = high
                bestIndices = indices
            }

            if iteration == 2 or error == 0
            {
                break
            }

            // Solve the two-endpoint least-squares system with integer weights scaled to sixteen.
            // Its sums and products remain within signed 32 bits for sixteen RGBA8 texels.
            var lowSum, highSum: S32x4
            var aa, ab, bb:      s32
            for i in 16_u32
            {
                let weight  = (Mode6Weights[indices[i]] + 2) / 4
                let inverse = 16 - weight
                lowSum  += readBlockTexel(i * FitGroupLanes + lane) * inverse
                highSum += readBlockTexel(i * FitGroupLanes + lane) * weight
                aa      += inverse * inverse
                ab      += inverse * weight
                bb      += weight * weight
            }

            let determinant = aa * bb - ab * ab
            if determinant <= 0
            {
                break
            }

            let previousLow   = low
            let previousHigh  = high
            let lowNumerator  = lowSum * bb - highSum * ab
            let highNumerator = highSum * aa - lowSum * ab
            for channel in 4_u32
            {
                low[channel]  = fitEndpoint(lowNumerator[channel], determinant)
                high[channel] = fitEndpoint(highNumerator[channel], determinant)
            }

            low  = quantizeEnd(low, parity)
            high = quantizeEnd(high, parity)

            // Restore the last accepted endpoints if the candidate is rejected on the next turn.
            var refinedError = 0_s32
            for i in 16_u32
            {
                let weight = Mode6Weights[indices[i]]
                let color  = (low * (64 - weight) + high * weight + 32) >> 6
                refinedError += squaredError(readBlockTexel(i * FitGroupLanes + lane) - color)
            }

            if refinedError >= seedError
            {
                low  = previousLow
                high = previousHigh
                break
            }
        }
    }

    low     = bestLow
    high    = bestHigh
    indices = bestIndices

    // Mode 5 keeps independent color and alpha indices when alpha varies.
    var separateLow, separateHigh:  S32x4
    var colorIndices, alphaIndices: [16] u32
    var separateError = 0x7FFFFFFF_s32
    if minimum.w != maximum.w
    {
        var colorAxis = 0_u32
        for channel in 1_u32 until 3
        {
            if spread[channel] > spread[colorAxis]
            {
                colorAxis = channel
            }
        }

        separateLow  = readBlockTexel(lane)
        separateHigh = readBlockTexel(lane)
        for i in 1_u32 until 16
        {
            if readBlockTexel(i * FitGroupLanes + lane)[colorAxis] < separateLow[colorAxis]
            {
                separateLow = readBlockTexel(i * FitGroupLanes + lane)
            }

            if readBlockTexel(i * FitGroupLanes + lane)[colorAxis] > separateHigh[colorAxis]
            {
                separateHigh = readBlockTexel(i * FitGroupLanes + lane)
            }
        }

        // Seven-bit RGB endpoints expand by repeating their top bit; alpha keeps eight bits.
        for channel in 3_u32
        {
            let first = (separateLow[channel] * 127 + 127) / 255
            let last  = (separateHigh[channel] * 127 + 127) / 255
            separateLow[channel]  = (first << 1) | (first >> 6)
            separateHigh[channel] = (last << 1) | (last >> 6)
        }

        separateLow.w  = minimum.w
        separateHigh.w = maximum.w

        var savedLow  = separateLow
        var savedHigh = separateHigh
        for iteration in 3_u32
        {
            var palette: [4] S32x4
            for entry in 4_u32
            {
                let weight = Mode5Weights[entry]
                palette[entry] = (separateLow * (64 - weight) + separateHigh * weight + 32) >> 6
            }

            var candidateColors, candidateAlpha: [16] u32
            var error = 0_s32
            for i in 16_u32
            {
                let texel     = readBlockTexel(i * FitGroupLanes + lane)
                var bestColor = 0x7FFFFFFF_s32
                var bestAlpha = 0x7FFFFFFF_s32
                for entry in 4_u32
                {
                    var delta = texel - palette[entry]
                    bestAlpha = Swag.min(bestAlpha, paletteRank(delta.w * delta.w, entry))
                    delta.w   = 0
                    bestColor = Swag.min(bestColor, paletteRank(squaredError(delta), entry))
                }

                candidateColors[i] = cast(u32, bestColor & 15)
                candidateAlpha[i]  = cast(u32, bestAlpha & 15)
                error += (bestColor >> 4) + (bestAlpha >> 4)
            }

            if error >= separateError
            {
                break
            }

            separateError = error
            colorIndices  = candidateColors
            alphaIndices  = candidateAlpha
            savedLow      = separateLow
            savedHigh     = separateHigh
            if iteration == 2 or error == 0
            {
                break
            }

            // Solve independent color and alpha lines against their own index streams.
            var colorLowSum, colorHighSum: S32x4
            var colorAA, colorAB, colorBB: s32
            var alphaLowSum, alphaHighSum: s32
            var alphaAA, alphaAB, alphaBB: s32
            for i in 16_u32
            {
                let colorWeight  = (Mode5Weights[colorIndices[i]] + 2) / 4
                let colorInverse = 16 - colorWeight
                colorLowSum  += readBlockTexel(i * FitGroupLanes + lane) * colorInverse
                colorHighSum += readBlockTexel(i * FitGroupLanes + lane) * colorWeight
                colorAA      += colorInverse * colorInverse
                colorAB      += colorInverse * colorWeight
                colorBB      += colorWeight * colorWeight
                let alphaWeight  = (Mode5Weights[alphaIndices[i]] + 2) / 4
                let alphaInverse = 16 - alphaWeight
                alphaLowSum  += readBlockTexel(i * FitGroupLanes + lane).w * alphaInverse
                alphaHighSum += readBlockTexel(i * FitGroupLanes + lane).w * alphaWeight
                alphaAA      += alphaInverse * alphaInverse
                alphaAB      += alphaInverse * alphaWeight
                alphaBB      += alphaWeight * alphaWeight
            }

            let colorDet = colorAA * colorBB - colorAB * colorAB
            if colorDet > 0
            {
                let first = colorLowSum * colorBB - colorHighSum * colorAB
                let last  = colorHighSum * colorAA - colorLowSum * colorAB
                for channel in 3_u32
                {
                    let lowValue  = fitEndpoint(first[channel], colorDet)
                    let highValue = fitEndpoint(last[channel], colorDet)
                    let lowCode   = (lowValue * 127 + 127) / 255
                    let highCode  = (highValue * 127 + 127) / 255
                    separateLow[channel]  = (lowCode << 1) | (lowCode >> 6)
                    separateHigh[channel] = (highCode << 1) | (highCode >> 6)
                }
            }

            let alphaDet = alphaAA * alphaBB - alphaAB * alphaAB
            if alphaDet > 0
            {
                separateLow.w  = fitEndpoint(alphaLowSum * alphaBB - alphaHighSum * alphaAB, alphaDet)
                separateHigh.w = fitEndpoint(alphaHighSum * alphaAA - alphaLowSum * alphaAB, alphaDet)
            }
        }

        separateLow  = savedLow
        separateHigh = savedHigh

        // Check adjacent RGB codes against the actual rounded interpolation, not just endpoint error.
        for channel in 3_u32
        {
            for end in 2_u32
            {
                let original         = end == 0 ? separateLow[channel] : separateHigh[channel]
                let originalCode     = original >> 1
                var bestValue        = original
                var bestChannelError = 0x7FFFFFFF_s32
                var originalError    = 0_s32
                for choice in 3_s32
                {
                    let code  = Swag.min(Swag.max(originalCode + choice - 1, 0), 127)
                    let value = (code << 1) | (code >> 6)
                    var error = 0_s32
                    for i in 16_u32
                    {
                        let weight  = Mode5Weights[colorIndices[i]]
                        let first   = end == 0 ? value : separateLow[channel]
                        let last    = end == 1 ? value : separateHigh[channel]
                        let decoded = (first * (64 - weight) + last * weight + 32) >> 6
                        let delta   = readBlockTexel(i * FitGroupLanes + lane)[channel] - decoded
                        error += delta * delta
                    }

                    if choice == 1
                    {
                        originalError = error
                    }

                    if error < bestChannelError
                    {
                        bestChannelError = error
                        bestValue        = value
                    }
                }

                separateError += bestChannelError - originalError
                if end == 0
                {
                    separateLow[channel] = bestValue
                }
                else
                {
                    separateHigh[channel] = bestValue
                }
            }
        }
    }

    // Shortlist partitions closest to a two-color clustering, then fit each subset.
    let opaque         = minimum.w == 255
    let transparent    = maximum.w == 0
    var partitionError = Swag.min(bestError, separateError)
    var bestPartition  = 0_u32
    var partitionMode  = 0_u32
    var partitionLow, partitionHigh: [2] PartitionEnd
    var partitionIndices: [16] u32
    var hasPartition   = false
    if partitionError > 128 and not transparent
    {
        // Detailed blocks use the wider shortlist; gentle blocks usually settle earlier.
        let candidateLimit = partitionError < DetailedBlockError ? 16_u32 : PartitionCandidates
        var cluster        = 0_u32
        for i in 16_u32
        {
            var first = readBlockTexel(i * FitGroupLanes + lane) - low
            var last  = readBlockTexel(i * FitGroupLanes + lane) - high
            if opaque
            {
                first.w = 0
                last.w  = 0
            }

            if squaredError(last) < squaredError(first)
            {
                cluster |= 1_u32 << i
            }
        }

        for _ in 2_u32
        {
            var firstSum, lastSum:     S32x4
            var firstCount, lastCount: s32
            for i in 16_u32
            {
                if (cluster >> i) & 1
                {
                    lastSum   += readBlockTexel(i * FitGroupLanes + lane)
                    lastCount += 1
                }
                else
                {
                    firstSum   += readBlockTexel(i * FitGroupLanes + lane)
                    firstCount += 1
                }
            }

            if firstCount == 0 or lastCount == 0
            {
                break
            }

            let firstCenter = firstSum / firstCount
            let lastCenter  = lastSum / lastCount
            var nextCluster = 0_u32
            for i in 16_u32
            {
                var first = readBlockTexel(i * FitGroupLanes + lane) - firstCenter
                var last  = readBlockTexel(i * FitGroupLanes + lane) - lastCenter
                if opaque
                {
                    first.w = 0
                    last.w  = 0
                }

                if squaredError(last) < squaredError(first)
                {
                    nextCluster |= 1_u32 << i
                }
            }

            if nextCluster == cluster
            {
                break
            }

            cluster = nextCluster
        }

        // Visit distance buckets in order, and partition numbers in order within a bucket.
        var selected = 0_u32
        var ids      = 0_u32
        for distanceClass in 0_u32 to 8
        {
            for partition in 64_u32
            {
                let mask     = GpuPartitions[partition] & 0xFFFF
                let distance = cast(u32, Swag.countOnes(mask ^ cluster))
                if Swag.min(distance, 16 - distance) != distanceClass
                {
                    continue
                }

                // Both shortlist lengths are multiples of four.
                ids |= partition << ((selected & 3) * 8)
                if (selected & 3) == 3
                {
                    PartitionList[(selected >> 2) * FitGroupLanes + lane] = ids
                    ids = 0
                }

                selected += 1
                if selected == candidateLimit
                {
                    break
                }
            }

            if selected == candidateLimit
            {
                break
            }
        }

        // Fit one candidate per active lane even when adjacent blocks selected different masks.
        for candidate in candidateLimit
        {
            let word      = PartitionList[(candidate >> 2) * FitGroupLanes + lane]
            let partition = (word >> ((candidate & 3) * 8)) & 255
            let mask      = GpuPartitions[partition] & 0xFFFF
            var endsLow, endsHigh:   [2] PartitionEnd
            var endsLow1, endsHigh1: [2] PartitionEnd

            // Rank partitions by error alone. Only the winning lines need texel indices.
            var error  = 0_s32
            var error1 = 0_s32
            for subset in 2_u32
            {
                // Carry the texel index with each channel extremum. Reversing the low
                // four bits for maxima makes both ties favor the first texel.
                let members       = subset == 0 ? mask ^ 0xFFFF : mask
                var minima: S32x4 = [4095, 4095, 4095, 4095]
                var maxima: S32x4 = [0, 0, 0, 0]
                var remaining     = members
                while remaining != 0
                {
                    let i     = cast(u32, Swag.trailingZeros(remaining))
                    let value = readBlockTexel(i * FitGroupLanes + lane) << 4
                    remaining &= remaining - 1
                    minima    = Swag.min(minima, value + cast(s32, i))
                    maxima    = Swag.max(maxima, value + cast(s32, 15 - i))
                }

                let subsetSpread = (maxima >> 4) - (minima >> 4)
                var subsetAxis   = 0_u32
                for channel in 1_u32 until (opaque ? 3_u32 : 4_u32)
                {
                    if subsetSpread[channel] > subsetSpread[subsetAxis]
                    {
                        subsetAxis = channel
                    }
                }

                let firstIndex = cast(u32, minima[subsetAxis] & 15)
                let lastIndex  = cast(u32, 15 - (maxima[subsetAxis] & 15))
                let first      = readBlockTexel(firstIndex * FitGroupLanes + lane)
                let last       = readBlockTexel(lastIndex * FitGroupLanes + lane)

                if error < partitionError
                {
                    endsLow[subset]  = quantizePartitionEnd(first, not opaque)
                    endsHigh[subset] = quantizePartitionEnd(last, not opaque)
                    var palette: [4] S32x4
                    for entry in 4_u32
                    {
                        let weight = Mode5Weights[entry]
                        palette[entry] = (endsLow[subset].value * (64 - weight) + endsHigh[subset].value * weight + 32) >> 6
                    }

                    remaining = members
                    while remaining != 0
                    {
                        let i     = cast(u32, Swag.trailingZeros(remaining))
                        let texel = readBlockTexel(i * FitGroupLanes + lane)
                        remaining &= remaining - 1
                        var best = 0x7FFFFFFF_s32
                        for entry in 4_u32
                        {
                            best = Swag.min(best, squaredError(texel - palette[entry]))
                        }

                        error += best
                        if error >= partitionError
                        {
                            break
                        }
                    }
                }

                if opaque and error1 < partitionError
                {
                    var bestQuantization = 0x7FFFFFFF_s32
                    for bit in 2_s32
                    {
                        let first1     = quantizeMode1End(first, bit)
                        let last1      = quantizeMode1End(last, bit)
                        var firstDelta = first - first1
                        var lastDelta  = last - last1
                        firstDelta.w = 0
                        lastDelta.w  = 0
                        let quantization = squaredError(firstDelta) + squaredError(lastDelta)
                        if quantization < bestQuantization
                        {
                            bestQuantization        = quantization
                            endsLow1[subset].value  = first1
                            endsHigh1[subset].value = last1
                            endsLow1[subset].bit    = cast(u32, bit)
                            endsHigh1[subset].bit   = cast(u32, bit)
                        }
                    }

                    var palette1: [8] S32x4
                    for entry in 8_u32
                    {
                        let weight = Mode1Weights[entry]
                        palette1[entry] = (endsLow1[subset].value * (64 - weight) + endsHigh1[subset].value * weight + 32) >> 6
                    }

                    remaining = members
                    while remaining != 0
                    {
                        let i     = cast(u32, Swag.trailingZeros(remaining))
                        let texel = readBlockTexel(i * FitGroupLanes + lane)
                        remaining &= remaining - 1
                        var best = 0x7FFFFFFF_s32
                        for entry in 8_u32
                        {
                            best = Swag.min(best, squaredError(texel - palette1[entry]))
                        }

                        error1 += best
                        if error1 >= partitionError
                        {
                            break
                        }
                    }
                }

                // Neither mode can recover once both partial errors exceed the best block.
                if error >= partitionError and (not opaque or error1 >= partitionError)
                {
                    break
                }
            }

            if error < partitionError
            {
                partitionError = error
                bestPartition  = partition
                partitionLow   = endsLow
                partitionHigh  = endsHigh
                partitionMode  = opaque ? 3 : 7
                hasPartition   = true
            }

            if opaque and error1 < partitionError
            {
                partitionError = error1
                bestPartition  = partition
                partitionLow   = endsLow1
                partitionHigh  = endsHigh1
                partitionMode  = 1
                hasPartition   = true
            }
        }
    }

    // Refine the chosen two-subset fit, keeping each previous line if quantization loses quality.
    if hasPartition
    {
        let mask   = GpuPartitions[bestPartition] & 0xFFFF
        let levels = partitionMode == 1 ? 8_u32 : 4_u32
        for subset in 2_u32
        {
            // Recreate the first minimum for each texel before fitting the winning subset.
            var palette: [8] S32x4
            for entry in levels
            {
                let weight = partitionMode == 1 ? Mode1Weights[entry] : Mode5Weights[entry]
                palette[entry] = (partitionLow[subset].value * (64 - weight) + partitionHigh[subset].value * weight + 32) >> 6
            }

            for i in 16_u32
            {
                if ((mask >> i) & 1) == subset
                {
                    let texel = readBlockTexel(i * FitGroupLanes + lane)
                    var best  = 0x7FFFFFFF_s32
                    for entry in levels
                    {
                        best = Swag.min(best, paletteRank(squaredError(texel - palette[entry]), entry))
                    }

                    partitionIndices[i] = cast(u32, best & 15)
                }
            }

            for _ in 2_u32
            {
                var aa, ab, bb:      s32
                var lowSum, highSum: S32x4
                var oldError = 0_s32
                for i in 16_u32
                {
                    if ((mask >> i) & 1) == subset
                    {
                        let index  = partitionIndices[i]
                        let weight = partitionMode == 1 ? Mode1Weights[index] : Mode5Weights[index]
                        let color  = (partitionLow[subset].value * (64 - weight) + partitionHigh[subset].value * weight + 32) >> 6
                        oldError += squaredError(readBlockTexel(i * FitGroupLanes + lane) - color)
                        let b = (weight + 2) / 4
                        let a = 16 - b
                        aa      += a * a
                        ab      += a * b
                        bb      += b * b
                        lowSum  += readBlockTexel(i * FitGroupLanes + lane) * a
                        highSum += readBlockTexel(i * FitGroupLanes + lane) * b
                    }
                }

                let determinant = aa * bb - ab * ab
                if determinant <= 0 or oldError == 0
                {
                    break
                }

                let firstNumerator = lowSum * bb - highSum * ab
                let lastNumerator  = highSum * aa - lowSum * ab
                var first, last: S32x4
                for channel in 4_u32
                {
                    first[channel] = fitEndpoint(firstNumerator[channel], determinant)
                    last[channel]  = fitEndpoint(lastNumerator[channel], determinant)
                }

                var newLow, newHigh: PartitionEnd
                if partitionMode == 1
                {
                    var bestQuantization = 0x7FFFFFFF_s32
                    for bit in 2_s32
                    {
                        let first1     = quantizeMode1End(first, bit)
                        let last1      = quantizeMode1End(last, bit)
                        var firstDelta = first - first1
                        var lastDelta  = last - last1
                        firstDelta.w = 0
                        lastDelta.w  = 0
                        let quantization = squaredError(firstDelta) + squaredError(lastDelta)
                        if quantization < bestQuantization
                        {
                            bestQuantization = quantization
                            newLow.value     = first1
                            newHigh.value    = last1
                            newLow.bit       = cast(u32, bit)
                            newHigh.bit      = cast(u32, bit)
                        }
                    }
                }
                else
                {
                    newLow  = quantizePartitionEnd(first, not opaque)
                    newHigh = quantizePartitionEnd(last, not opaque)
                }

                var candidate: [16] u32
                var newError = 0_s32
                for i in 16_u32
                {
                    if ((mask >> i) & 1) == subset
                    {
                        var best = 0x7FFFFFFF_s32
                        for entry in 0_u32 until levels
                        {
                            let weight = partitionMode == 1 ? Mode1Weights[entry] : Mode5Weights[entry]
                            let color  = (newLow.value * (64 - weight) + newHigh.value * weight + 32) >> 6
                            best = Swag.min(best, paletteRank(squaredError(readBlockTexel(i * FitGroupLanes + lane) - color), entry))
                        }

                        candidate[i] = cast(u32, best & 15)
                        newError     += best >> 4
                    }
                }

                if newError >= oldError
                {
                    break
                }

                partitionLow[subset]  = newLow
                partitionHigh[subset] = newHigh
                for i in 16_u32
                {
                    if ((mask >> i) & 1) == subset
                    {
                        partitionIndices[i] = candidate[i]
                    }
                }
            }
        }
    }

    var block: BlockWriter
    if hasPartition
    {
        let shape     = GpuPartitions[bestPartition]
        let mask      = shape & 0xFFFF
        let anchor    = shape >> 16
        let indexBits = partitionMode == 1 ? 3_u32 : 2_u32
        let indexTop  = (1_u32 << indexBits) - 1
        for subset in 2_u32
        {
            let firstIndex = subset == 0 ? 0_u32 : anchor
            if partitionIndices[firstIndex] > indexTop / 2
            {
                let first = partitionLow[subset]
                partitionLow[subset]  = partitionHigh[subset]
                partitionHigh[subset] = first
                for i in 16_u32
                {
                    if ((mask >> i) & 1) == subset
                    {
                        partitionIndices[i] = indexTop - partitionIndices[i]
                    }
                }
            }
        }

        let bits = partitionMode == 1 ? 6_u32 : opaque ? 7_u32 : 5_u32
        block.put(1_u32 << partitionMode, partitionMode + 1)
        block.put(bestPartition, 6)
        for channel in 0_u32 until (opaque ? 3_u32 : 4_u32)
        {
            for subset in 2_u32
            {
                let shift = partitionMode == 1 ? 2_u32 : opaque ? 1_u32 : 3_u32
                block.put(cast(u32, partitionLow[subset].value[channel]) >> shift, bits)
                block.put(cast(u32, partitionHigh[subset].value[channel]) >> shift, bits)
            }
        }

        for subset in 2_u32
        {
            block.put(partitionLow[subset].bit, 1)
            if partitionMode != 1
            {
                block.put(partitionHigh[subset].bit, 1)
            }
        }

        for i in 16_u32
        {
            block.put(partitionIndices[i], i == 0 or i == anchor ? indexBits - 1 : indexBits)
        }
    }
    else if separateError < bestError
    {
        // The two index streams have independent anchors, so flip their endpoints separately.
        if colorIndices[0] >= 2
        {
            for channel in 3_u32
            {
                let first = separateLow[channel]
                separateLow[channel]  = separateHigh[channel]
                separateHigh[channel] = first
            }

            for i in 16_u32
            {
                colorIndices[i] = 3 - colorIndices[i]
            }
        }

        if alphaIndices[0] >= 2
        {
            let first = separateLow.w
            separateLow.w  = separateHigh.w
            separateHigh.w = first
            for i in 16_u32
            {
                alphaIndices[i] = 3 - alphaIndices[i]
            }
        }

        block.put(32, 6)
        block.put(0, 2)
        for channel in 3_u32
        {
            block.put(cast(u32, separateLow[channel] >> 1), 7)
            block.put(cast(u32, separateHigh[channel] >> 1), 7)
        }

        block.put(cast(u32, separateLow.w), 8)
        block.put(cast(u32, separateHigh.w), 8)
        block.put(colorIndices[0], 1)
        for i in 1_u32 until 16
        {
            block.put(colorIndices[i], 2)
        }

        block.put(alphaIndices[0], 1)
        for i in 1_u32 until 16
        {
            block.put(alphaIndices[i], 2)
        }
    }
    else
    {
        // The index of the first texel has no high bit. Turn the line around when it needs one.
        if indices[0] >= 8
        {
            let first = low
            low  = high
            high = first
            for i in 16_u32
            {
                indices[i] = 15 - indices[i]
            }
        }

        block.mode6Endpoints(low, high)
        block.put(indices[0], 3)
        for i in 1_u32 until 16
        {
            block.put(indices[i], 4)
        }
    }

    let blocks = push.destination.items()
    let start  = (at.y * grid.x + at.x) * 4
    for i in 4_u32
    {
        blocks[start + i] = block.words[i]
    }
}

#[Swag.Inline]
private func packSamples!{SHIFT: u32}(a, b, c, d: U32x8)->U8x32
{
    // Narrowing works independently in the two 128-bit halves. Interleave
    // the four-byte groups so every output word is in horizontal order.
    const Order: U32x8 = [0, 4, 1, 5, 2, 6, 3, 7]
    let ab = packSigned(cast #bit(S32x8, (a >> SHIFT) & 255), cast #bit(S32x8, (b >> SHIFT) & 255))
    let cd = packSigned(cast #bit(S32x8, (c >> SHIFT) & 255), cast #bit(S32x8, (d >> SHIFT) & 255))
    return cast #bit(U8x32, permute(cast #bit(U32x8, packUnsigned(ab, cd)), Order))
}

private const RedGreenBytes: U8x16 = [0, 4, 8, 12, 1, 5, 9, 13, 128, 128, 128, 128, 128, 128, 128, 128]

// Four reds followed by four greens form two adjacent BC4 inputs.
#[Swag.Inline]
private func gatherRedGreen(a, b: U32x8)->U8x32
{
    const Order: U32x8 = [0, 1, 4, 5, 2, 3, 6, 7]
    let left  = shuffle(cast #bit(U8x32, a), join(RedGreenBytes, RedGreenBytes))
    let right = shuffle(cast #bit(U8x32, b), join(RedGreenBytes, RedGreenBytes))
    let pairs = interleaveLow(cast #bit(U64x4, left), cast #bit(U64x4, right))
    return cast #bit(U8x32, permute(cast #bit(U32x8, pairs), Order))
}

// RGB8 occupies three vectors per sixteen pixels. A selector with the high bit
// set contributes zero, so the three shuffles can be combined without blending.
private func channelSelector(channel, vector: u32)->U8x16
{
    var indices: [16] u8
    for i in 16_u32
    {
        let at = i * 3 + channel
        indices[i] = at / 16 == vector ? cast(u8, at % 16) : 128
    }

    return cast #bit(U8x16, indices)
}

#[Swag.Inline]
private func packRgbSamples!{CHANNEL: u32}(a, b, c: U8x32)->U8x32
{
    const First  = #run channelSelector(CHANNEL, 0)
    const Middle = #run channelSelector(CHANNEL, 1)
    const Last   = #run channelSelector(CHANNEL, 2)
    return shuffle(a, join(First, First)) | shuffle(b, join(Middle, Middle)) | shuffle(c, join(Last, Last))
}

// Each half of a sixteen-pixel RGB run needs bytes from only two
// adjacent input vectors. Interleave four red and four green samples.
private func pairSelector(half, vector: u32)->U8x16
{
    var indices: [16] u8
    for i in 16_u32
    {
        let pixel = half * 8 + i / 8 * 4 + i % 4
        let at    = pixel * 3 + i / 4 % 2
        indices[i] = at / 16 == vector ? cast(u8, at % 16) : 128
    }

    return cast #bit(U8x16, indices)
}

#[Swag.Inline]
private func packRgbPairs!{HALF: u32}(a, b: U8x32)->U8x32
{
    const First = #run pairSelector(HALF, HALF)
    const Last  = #run pairSelector(HALF, HALF + 1)
    return shuffle(a, join(First, First)) | shuffle(b, join(Last, Last))
}

private func copyBand(source: [..] const u8, target: [..] u8)
    where lends target
    where waits
{
    const Chunk = 64_u64 * 1024
    let parts = Swag.partsOf(target, Chunk)
    parallel for |const source, const parts| i in parts.count()
    {
        let start = i * Chunk
        let dest  = parts[i]
        Slice.copy(dest, source[start until start + dest.count])
    }
}

private func packColorBand(pixels: [..] const u8, target: [..] u8, width: u64, rgb: bool, channels: u64)
    where lends target
    where waits
{
    if channels == 1
    {
        packBand!{1}(pixels, target, width, rgb)
    }
    else
    {
        packBand!{2}(pixels, target, width, rgb)
    }
}

private func packBand!{CHANNELS: u64}(pixels: [..] const u8, target: [..] u8, width: u64, rgb: bool)
    where lends target
    where waits
{
    // Keep consecutive full block rows together. The final part may
    // contain fewer rows, including a partial block at the image edge.
    let stride = ((width + 3) & ~3_u64) * CHANNELS
    let blocks = (target.count / stride + 3) / 4
    let workers = Math.max(cast(u64, Swag.workerCount()), 1)
    let lines = ((blocks + workers - 1) / workers) * 4
    let parts = Swag.partsOf(target, stride * lines)
    parallel for |pixels, const parts, width, rgb, lines| part in parts.count()
    {
        let start = part * lines * width
        let dest  = parts[part]
        // Single-plane or paired rows without padding form one continuous run.
        let run = width % 32 == 0 ? dest.count / CHANNELS : width
        if rgb
        {
            packChannelRows!{CHANNELS, 3}(pixels[start * 3 to], dest, run)
        }
        else
        {
            packChannelRows!{CHANNELS}(pixels[start * 4 to], dest, run)
        }
    }
}

// A word holds four horizontal samples of one channel. Write directly to the
// upload mapping, repeating the right edge to keep the shader loads aligned.
private func packChannelRows!{CHANNELS: u64, STEP: u64 = 4}(pixels: [..] const u8, target: [..] u8, width: u64)
{
    let pitch  = (width + 3) & ~3_u64
    let stride = pitch * CHANNELS
    for y in target.count / stride
    {
        let row    = target[y * stride to]
        let source = pixels[y * width * STEP to]
        var x      = 0_u64
        while x + 32 <= width
        {
            #static if STEP == 3
            {
                // Align two groups of sixteen RGB pixels for lane-local shuffles.
                let lo  = Slice.loadAt!{U8x32}(source, x * 3)
                let mid = Slice.loadAt!{U8x32}(source, x * 3 + 32)
                let hi  = Slice.loadAt!{U8x32}(source, x * 3 + 64)
                let a   = join(lowHalf(lo), highHalf(mid))
                let b   = join(highHalf(lo), lowHalf(hi))
                let c   = join(lowHalf(mid), highHalf(hi))
                #static if CHANNELS == 2
                {
                    let first = packRgbPairs!{0}(a, b)
                    let last  = packRgbPairs!{1}(b, c)
                    Slice.storeAt(row, x * 2, join(lowHalf(first), lowHalf(last)))
                    Slice.storeAt(row, x * 2 + 32, join(highHalf(first), highHalf(last)))
                }
                else
                {
                    Slice.storeAt(row, x, packRgbSamples!{0}(a, b, c))
                    #static if CHANNELS == 3
                    {
                        Slice.storeAt(row, pitch + x, packRgbSamples!{1}(a, b, c))
                        Slice.storeAt(row, pitch * 2 + x, packRgbSamples!{2}(a, b, c))
                    }
                }
            }
            else
            {
                let a = Slice.loadAt!{U32x8}(source, x * 4)
                let b = Slice.loadAt!{U32x8}(source, x * 4 + 32)
                let c = Slice.loadAt!{U32x8}(source, x * 4 + 64)
                let d = Slice.loadAt!{U32x8}(source, x * 4 + 96)
                #static if CHANNELS == 2
                {
                    Slice.storeAt(row, x * 2, gatherRedGreen(a, b))
                    Slice.storeAt(row, x * 2 + 32, gatherRedGreen(c, d))
                }
                else
                {
                    Slice.storeAt(row, x, packSamples!{0}(a, b, c, d))
                    #static if CHANNELS == 3
                    {
                        Slice.storeAt(row, pitch + x, packSamples!{8}(a, b, c, d))
                        Slice.storeAt(row, pitch * 2 + x, packSamples!{16}(a, b, c, d))
                    }
                }
            }

            x += 32
        }

        #static if STEP == 4 and CHANNELS <= 2
        {
            // Complete four-pixel groups need no edge handling. Leave only
            // the final partial word for the clamped scalar loop.
            while x + 4 <= width
            {
                let pixels4 = Slice.loadAt!{U8x16}(source, x * 4)
                let packed  = shuffle(pixels4, RedGreenBytes)
                #static if CHANNELS == 2
                {
                    Slice.storeAt(row, x * 2, cast #bit(U64x2, packed)[0])
                }
                else
                {
                    Slice.storeAt(row, x, cast #bit(U32x4, packed)[0])
                }

                x += 4
            }
        }

        while x < pitch
        {
            for channel in CHANNELS
            {
                let offset = CHANNELS == 2 ? (x / 4) * 8 + channel * 4 + x % 4 : channel * pitch + x
                row[offset] = source[Math.min(x, width - 1) * STEP + channel]
            }

            x += 1
        }
    }
}

private struct ChannelPush
{
    source:      Gpu.Canvas.ConstElements!{u32}
    destination: Gpu.Canvas.Elements!{U32x2}
    width:       u32
    height:      u32
    fits:        Gpu.Canvas.ConstElements!{u32}
    innerOffset: u32
    channels:    u32
}

// One invocation per channel and block. Each vector lane holds one row.
// One 32-lane row reads 128 consecutive bytes from the upload mapping.
#[Swag.Shader.Compute(32, 2)]
private func fitChannels(push: ChannelPush)
{
    let id          = Swag.Shader.globalInvocationId()
    let size: U32x2 = [push.width, push.height]
    let grid        = (size + 3) / 4
    if Swag.vecAny(id.xy >= grid)
    {
        return
    }

    let pixels      = push.source.items()
    let fits        = push.fits
    let output      = push.destination.items()
    let block       = id.y * grid.x + id.x
    let stride      = grid.x * push.channels
    let base        = id.z * grid.x + id.x
    let top         = push.height - 1 - id.y * 4
    let rows: U32x4 = [pixels[base + top * stride],
                       pixels[base + (Swag.max(top, 1) - 1) * stride],
                       pixels[base + (Swag.max(top, 2) - 2) * stride],
                       pixels[base + (Swag.max(top, 3) - 3) * stride]]
    // BC4 and BC5 already have their output order within each row.
    // The three-channel fallback keeps blue in a separate trailing plane.
    var offset = id.y * stride + base
    if push.channels == 3
    {
        offset = id.z == 2 ? grid.x * grid.y * 2 + block : block * 2 + id.z
    }

    output[offset] = fitChannelRows(rows, fits, push.innerOffset)
}

private struct NormalPush
{
    source:      Gpu.Canvas.ConstElements!{U32x4}
    destination: Gpu.Canvas.Elements!{U32x2}
    width:       u32
    height:      u32
    fits:        Gpu.Canvas.ConstElements!{u32}
    innerOffset: u32
}

private func packNormalRow(row: U32x4)->u32
{
    return (row.x & 255) | ((row.y & 255) << 8) | ((row.z & 255) << 16) | (row.w << 24)
}

#[Swag.Shader.Compute(FitGroupSide, FitGroupSide)]
private func fitNormals(push: NormalPush)
{
    let at      = Swag.Shader.globalInvocationId().xy
    let columns = push.width / 4
    let height  = (push.height + 3) / 4
    if at.x >= columns or at.y >= height
    {
        return
    }

    let pixels = push.source.items()
    let fits   = push.fits
    let output = push.destination.items()
    let block  = at.y * columns + at.x
    let top    = push.height - 1 - at.y * 4
    let a      = pixels[at.x + top * columns]
    let b      = pixels[at.x + (Swag.max(top, 1) - 1) * columns]
    let c      = pixels[at.x + (Swag.max(top, 2) - 2) * columns]
    let d      = pixels[at.x + (Swag.max(top, 3) - 3) * columns]
    for channel in 3_u32
    {
        let shift       = channel * 8
        let rows: U32x4 = [packNormalRow(a >> shift), packNormalRow(b >> shift),
                           packNormalRow(c >> shift), packNormalRow(d >> shift)]
        let offset = channel == 2 ? columns * height * 2 + block : block * 2 + channel
        output[offset] = fitChannelRows(rows, fits, push.innerOffset)
    }
}

// When the endpoints differ by at most seven, the eight-entry palette
// contains every integer between them. Store the first matching selector
// for each offset in three bits, following the CPU's tie order.
private func exactChannelCodes()->[8] u32
{
    var result: #returntype
    const Weights: [8] u32 = [7, 0, 6, 5, 4, 3, 2, 1]
    for span in 1_u32 to 7
    {
        for sample in 0_u32 to span
        {
            for weight, index in Weights
            {
                if span * weight / 7 == sample
                {
                    result[span] |= cast(u32, index) << (3 * sample)
                    break
                }
            }
        }
    }

    return result
}

private const ExactCodes = #run exactChannelCodes()

private func fitChannelRows(rows: U32x4, fits: Gpu.Canvas.ConstElements!{u32}, innerOffset: u32)->U32x2
{
    var best = 0xFFFFFFFF_u32
    var first, second: u32
    for trial in 2_u32
    {
        let inner = trial == 1
        // Keep the four row reductions independent until the last column.
        let column = rows & 255
        var minima = inner ? Swag.vecSelect(column == 0, column + 255, column) : column
        var maxima = inner ? Swag.vecSelect(column == 255, column & 0, column) : column
        for x in 1_u32 until 4
        {
            let v = (rows >> (8 * x)) & 255
            minima = Swag.min(minima, inner ? Swag.vecSelect(v == 0, v + 255, v) : v)
            maxima = Swag.max(maxima, inner ? Swag.vecSelect(v == 255, v & 0, v) : v)
        }

        let low  = Swag.min(Swag.min(minima.x, minima.y), Swag.min(minima.z, minima.w))
        let high = Swag.max(Swag.max(maxima.x, maxima.y), Swag.max(maxima.z, maxima.w))
        if not inner and low == high
        {
            first  = low * 257
            second = 0
            break
        }

        // Each byte is at least low except for the reserved zeros in
        // the inner palette. Subtract four endpoints per word without
        // borrowing across bytes on the full-range path.
        let span    = high - low
        let offsets = inner ? rows : rows - low * 0x01010101
        if not inner and span <= 7
        {
            let selectors = ExactCodes[span]
            // Each offset is at most seven. Tripling cannot carry between bytes.
            let distances = offsets * 3
            var exact: U32x4 = [0, 0, 0, 0]
            for x in 4_u32
            {
                let shifts = (distances >> (8 * x)) & 31
                let indices: U32x4 = [selectors >> shifts.x, selectors >> shifts.y,
                                      selectors >> shifts.z, selectors >> shifts.w]
                exact |= (indices & 7) << (3 * x)
            }

            return [high | (low << 8) | (exact.x << 16) | (exact.y << 28),
                    (exact.y >> 4) | (exact.z << 8) | (exact.w << 20)]
        }

        let row          = span * (span + 1) / 2 + (inner ? innerOffset : 0)
        var codes: U32x4 = [0, 0, 0, 0]
        var errors: U32x4 = [0, 0, 0, 0]
        for x in 4_u32
        {
            let v             = (offsets >> (8 * x)) & 255
            let delta         = inner ? Swag.min(Swag.max(v, low), high) - low : v
            let slots         = delta + row
            let packed: U32x4 = [fits[slots.x >> 1], fits[slots.y >> 1], fits[slots.z >> 1], fits[slots.w >> 1]]
            var score         = Swag.vecSelect((slots & 1) == 0, packed, packed >> 16) & 65535
            if inner
            {
                score = Swag.vecSelect(v == 0, (v & 0) + 6, score)
                score = Swag.vecSelect(v == 255, (v & 0) + 7, score)
            }

            errors += score >> 3
            codes |= (score & 7) << (3 * x)
        }

        let error = (errors.x + errors.y) + (errors.z + errors.w)
        if error < best
        {
            best = error
            let ends = inner ? low | (high << 8) : high | (low << 8)
            first  = ends | (codes.x << 16) | (codes.y << 28)
            second = (codes.y >> 4) | (codes.z << 8) | (codes.w << 20)
        }

        if best == 0 or (low != 0 and high != 255)
        {
            break
        }
    }

    return [first, second]
}
