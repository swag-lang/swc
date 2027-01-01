#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

// Fits texture blocks with compute shaders on a borrowed device.
//
// Open it once and keep it for a series of images, so that they share its pipelines. An encoder is
// used from one thread at a time, as its device is. Close it before the device.
// [[Pixel.CompressedTextureSource.encode]] is the encoder of the CPU, which searches more modes.
#[Swag.Opaque, Swag.NoCopy]
public struct GpuTextureEncoder
{
    device:  maybe Gpu.IDevice
    compute: Gpu.ComputeContext
}

public impl GpuTextureEncoder
{
    // Returns a number that changes with the shaders, to tell apart the blocks kept from two of their versions.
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

    // Releases the pipelines. An encoder that is not open is left as it is.
    mtd close()
    {
        .compute.close()
        .device = null
    }

    // Encodes `image` as BC7 blocks, the first row of blocks at the top, and waits for the result.
    //
    // Every block uses mode 6, one line of RGBA colors fitted to its texels: noisy and multicolored
    // blocks lose more than with [[Pixel.CompressedTextureSource.encode]]. A block whose texels are all opaque
    // keeps alpha 255. The image is read as RGBA8, converted first when it has another format. Texels past an edge
    // that is not a multiple of four repeat the last column or row. An empty image fails with
    // [[Core.Errors.InvalidFormatError]], and one that exceeds a limit of the device fails before any work is submitted.
    mtd encodeBc7(image: Image)->CompressedTextureSource fail
        where waits
    {
        if let device = .device
        {
            return try .encodeBc7On(device, image)
        }

        fail ImageProcessingError{"the texture encoder must be open before it encodes"}
    }
}

impl GpuTextureEncoder
{
    private mtd encodeBc7On(device: Gpu.IDevice, image: Image)->CompressedTextureSource fail
        where waits
    {
        let outputSize = try compressedBlockByteCount(.BC7, image.width, image.height)
        var converted: Image
        var source     = ref image
        if image.pixelFormat != .RGBA8
        {
            converted = image.convertedSamplesTo(.RGBA8)
            source    = ref converted
        }

        let pixels = source.pixels.toSlice()
        let limit  = device.features().maxStorageBufferBytes
        if pixels.count > limit or outputSize > limit
        {
            fail ImageProcessingError{"the image exceeds the storage buffers of the device"}
        }

        let input = try createImageComputeBuffer(device, pixels.count, pixels, .Storage)
        defer releaseImageComputeBuffer(device, input)
        let output = try createImageComputeBuffer(device, outputSize)
        defer releaseImageComputeBuffer(device, output)
        let readback = try device.createBuffer({size: outputSize, usage: .CopyDest, memory: .Readback}, [])
        defer device.destroyBuffer(readback)

        let width  = cast(u32, image.width)
        let height = cast(u32, image.height)
        let push   = BlockPush{try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                               try Gpu.Canvas.Elements!{u32}.fromDescriptor(output.descriptor),
                               width,
                               height}
        var commands: Gpu.CommandList
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .AnyRead, .ShaderWrite))
        try .compute.dispatch(ref commands, fitBlock, push, (width + 3) / 4, (height + 3) / 4)
        commands.barrier(Gpu.Barrier.ofBuffer(output.handle, .ShaderWrite, .CopySource))
        commands.copyBuffer(output.handle, 0, readback, 0, outputSize)

        // The compute queue lets a device that also draws go on with its frame.
        let lists: [1] *const Gpu.CommandList = [ref commands]
        try device.wait(try device.submit({queue: .Compute, lists: lists}))
        try device.invalidateBuffer(readback, 0, outputSize)

        var result: #returntype
        try result.initialize(.BC7, {width: image.width, height: image.height}, isSrgb: false, hasAlpha: image.pixelFormat.hasAlpha(), alphaMode: image.alphaMode, sourceTopDown: true, data: try device.mapBuffer(readback))
        return result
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

private func squaredError(delta: S32x4)->s32 => delta.x * delta.x + delta.y * delta.y + delta.z * delta.z + delta.w * delta.w

// Returns an end of the line on seven bits and the bit that its lanes share: `parity`, or the closest one when it is negative.
private func quantizeEnd(value: S32x4, parity: s32)->S32x4
{
    let even = value & ~1
    let odd  = Swag.max(even - 1 + (value & 1) * 2, 1)
    if parity == 0
    {
        return even
    }

    if parity == 1
    {
        return odd
    }

    return squaredError(value - even) <= squaredError(value - odd) ? even : odd
}

// The words of a block, filled from the first bit.
private struct BlockWriter
{
    words:    [4] u32
    position: u32
}

private impl BlockWriter
{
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

// Fits one BC7 block of mode 6 by invocation. The words that it reads are RGBA8, the bottom row first. The blocks that it writes
// are packed little endian, the top row first, and repeat the texels of the edge.
#[Swag.Shader.Compute(8, 8)]
private func fitBlock(push: BlockPush)
{
    let at          = Swag.Shader.globalInvocationId().xy
    let size: U32x2 = [push.width, push.height]
    let grid        = (size + 3) / 4
    if Swag.vecAny(at >= grid)
    {
        return
    }

    let pixels         = push.source.items()
    var texels:  [16] S32x4
    var minimum: S32x4 = [255, 255, 255, 255]
    var maximum: S32x4 = [0, 0, 0, 0]
    for i in 16_u32
    {
        let corner: U32x2 = [i % 4, i / 4]
        let point         = Swag.min(at * 4 + corner, size - 1)
        let pixel         = pixels[(push.height - 1 - point.y) * push.width + point.x]
        texels[i] = cast(S32x4, [cast(s32, pixel & 255), cast(s32, (pixel >> 8) & 255), cast(s32, (pixel >> 16) & 255), cast(s32, pixel >> 24)])
        minimum   = Swag.min(minimum, texels[i])
        maximum   = Swag.max(maximum, texels[i])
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

    var low  = texels[0]
    var high = low
    for i in 1_u32 until 16
    {
        if texels[i][axis] < low[axis]
        {
            low = texels[i]
        }

        if texels[i][axis] > high[axis]
        {
            high = texels[i]
        }
    }

    let parity = minimum.w == 255 ? 1_s32 : maximum.w == 0 ? 0_s32 : -1_s32
    low  = quantizeEnd(low, parity)
    high = quantizeEnd(high, parity)

    var indices: [16] u32
    var bestError = 0x7FFFFFFF_s32

    // Keep the original fit unless a quantized refinement actually reduces its error.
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
            var best = squaredError(texels[i] - palette[0])
            for entry in 1_u32 until 16
            {
                let distance = squaredError(texels[i] - palette[entry])
                if distance < best
                {
                    best         = distance
                    candidate[i] = entry
                }
            }

            error += best
        }

        if error >= bestError
        {
            break
        }

        bestError = error
        indices   = candidate
        if iteration == 2 or error == 0
        {
            break
        }

        // A bounded integer gradient step corrects both endpoints against the selected indices.
        // Weights scaled to sixteen keep every intermediate within signed 32 bits.
        var lowDelta, highDelta: S32x4
        var lowScale, highScale: s32
        for i in 16_u32
        {
            let weight   = (Mode6Weights[indices[i]] + 2) / 4
            let inverse  = 16 - weight
            let residual = texels[i] - palette[indices[i]]
            lowDelta  += residual * inverse
            highDelta += residual * weight
            lowScale  += inverse * inverse
            highScale += weight * weight
        }

        let previousLow  = low
        let previousHigh = high
        if lowScale > 0
        {
            low = quantizeEnd(Swag.min(Swag.max(low + lowDelta * 16 / lowScale, 0), 255), parity)
        }

        if highScale > 0
        {
            high = quantizeEnd(Swag.min(Swag.max(high + highDelta * 16 / highScale, 0), 255), parity)
        }

        // Restore the last accepted endpoints if the candidate is rejected on the next turn.
        var refinedError = 0_s32
        for i in 16_u32
        {
            let weight = Mode6Weights[indices[i]]
            let color  = (low * (64 - weight) + high * weight + 32) >> 6
            refinedError += squaredError(texels[i] - color)
        }

        if refinedError >= bestError
        {
            low  = previousLow
            high = previousHigh
            break
        }
    }

    // The index of the first texel has no high bit. The line is turned around when it needs one.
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

    var block = BlockWriter{words: [64, 0, 0, 0], position: 7}
    for channel in 4_u32
    {
        block.put(cast(u32, low[channel] >> 1), 7)
        block.put(cast(u32, high[channel] >> 1), 7)
    }

    block.put(cast(u32, low.x & 1), 1)
    block.put(cast(u32, high.x & 1), 1)
    block.put(indices[0], 3)
    for i in 1_u32 until 16
    {
        block.put(indices[i], 4)
    }

    let blocks = push.destination.items()
    let start  = (at.y * grid.x + at.x) * 4
    for i in 4_u32
    {
        blocks[start + i] = block.words[i]
    }
}
