#global #[Swag.StrictSafety]

using Core

private struct IntegerFormatPush
{
    source:                    Gpu.Canvas.ConstElements!{u32}
    target:                    Gpu.Canvas.Elements!{u32}
    normalized:                Gpu.Canvas.ConstElements!{f32}
    samples, gridWidth:        u32
    sourceChannels, targetChannels: u32
    sourceBits, targetBits:    u32
    swapColors:                u32
}

private func readRawFormatSample(push: IntegerFormatPush, sample: u32)->u32
{
    let perWord = 32 / push.sourceBits
    let word = push.source[sample / perWord]
    return (word >> ((sample % perWord) * push.sourceBits)) & ((1_u32 << push.sourceBits) - 1)
}

private func readIntegerFormatSample(push: IntegerFormatPush, pixel, channel: u32)->u32
{
    let sourceHasAlpha = push.sourceChannels % 2 == 0
    let targetHasAlpha = push.targetChannels % 2 == 0
    var sourceChannel: u32
    if targetHasAlpha and channel + 1 == push.targetChannels
    {
        if not sourceHasAlpha
        {
            return (1_u32 << push.targetBits) - 1
        }
        sourceChannel = push.sourceChannels - 1
    }
    else if push.sourceChannels > 2
    {
        sourceChannel = push.swapColors != 0 ? 2 - channel : channel
    }

    let value = readRawFormatSample(push, pixel * push.sourceChannels + sourceChannel)
    if push.sourceBits == push.targetBits
    {
        return value
    }

    // One byte interval is exactly 257 steps at 16 bits. Division by 257 has
    // no half-way integer tie and gives the same nearest byte as the CPU store.
    return push.sourceBits == 8 ? value * 257 : (value + 128) / 257
}

private func readLuminanceFormatSample(push: IntegerFormatPush, pixel, channel: u32)->u32
{
    if channel != 0
    {
        return readIntegerFormatSample(push, pixel, channel)
    }

    let first = pixel * push.sourceChannels
    let red   = push.normalized[readRawFormatSample(push, first + push.swapColors * 2)]
    let green = push.normalized[readRawFormatSample(push, first + 1)]
    let blue  = push.normalized[readRawFormatSample(push, first + (1 - push.swapColors) * 2)]
    let gray = logicalGrayscaleLuminance(red, green, blue)
    return quantizePackedNormalized(gray, (1_u32 << push.targetBits) - 1)
}

internal func quantizePackedNormalized(value: f32, maximum: u32)->u32
{
    let scaled = Math.saturate(value) * cast(f32, maximum)
    let whole  = cast(u32, scaled)
    // The CPU's positive half ties round up. Compare the fraction directly so
    // values just below a tie cannot cross it in an extra floating-point addition.
    return whole + (scaled - cast(f32, whole) >= 0.5 ? 1_u32 : 0_u32)
}

// Use the native normalized values so a driver's division precision cannot
// shift a sample near an output quantization boundary.
internal func uploadPackedNormalizedLookup(device: Gpu.IDevice, bits: u32)->ImageComputeBuffer fail
{
    let count = 1_u32 << bits
    let divisor = cast(f32, count - 1)
    var normalized: Array!{f32}
    normalized.resize(count)
    for ref value, index in normalized
    {
        deref value = cast(f32, index) / divisor
    }
    let bytes = Slice.asBytes(normalized.toSlice())
    return try createImageComputeBuffer(device, bytes.count, bytes)
}

private func packIntegerFormat!{Luminance: bool}(push: IntegerFormatPush)
{
    let id = Swag.Shader.globalInvocationId()
    if id.x >= push.gridWidth
    {
        return
    }

    let word = id.y * push.gridWidth + id.x
    let lanes = 32 / push.targetBits
    let first = word * lanes
    if first >= push.samples
    {
        return
    }

    var packed: u32
    for lane in lanes
    {
        let sample = first + lane
        if sample < push.samples
        {
            let pixel = sample / push.targetChannels
            let channel = sample % push.targetChannels
            let value = Luminance ? readLuminanceFormatSample(push, pixel, channel) : readIntegerFormatSample(push, pixel, channel)
            packed |= value << (lane * push.targetBits)
        }
    }
    var target = push.target
    target[word] = packed
}

#[Swag.Shader.Compute(8, 8)]
private func integerFormatShader(push: IntegerFormatPush)
{
    packIntegerFormat!{false}(push)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func integerLuminanceShader(push: IntegerFormatPush)
{
    packIntegerFormat!{true}(push)
}

internal impl Image
{
    mtd writeIntegerFormatGpu(source: *const Image, input: Gpu.Descriptor, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let toBits = .pixelFormat.bitDepth()
        let fromBits = source.pixelFormat.bitDepth()
        let targetWords = cast(u32, (.byteCount + 3) / 4)
        let gridWidth = Math.min(targetWords, 4096_u32)
        let sourceBlueFirst = source.pixelFormat == .BGR8 or source.pixelFormat == .BGRA8
        let targetBlueFirst = .pixelFormat == .BGR8 or .pixelFormat == .BGRA8
        let luminance = source.pixelFormat.channels() > 2 and .pixelFormat.isGrayscale()
        var lookup: ImageComputeBuffer
        defer if lookup.handle.id { releaseImageComputeBuffer(device, lookup) }
        var push = IntegerFormatPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input),
                                     samples: cast(u32, .byteCount) * 8 / toBits, gridWidth: gridWidth,
                                     sourceChannels: cast(u32, source.bytesPerPixel) * 8 / fromBits,
                                     targetChannels: cast(u32, .bytesPerPixel) * 8 / toBits,
                                     sourceBits: fromBits, targetBits: toBits,
                                     swapColors: sourceBlueFirst != targetBlueFirst ? 1_u32 : 0_u32}
        if luminance
        {
            lookup = try uploadPackedNormalizedLookup(device, fromBits)
            push.normalized = try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor)
        }
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->IntegerFormatPush
        {
            var args = push
            args.target = target
            return args
        }

        let rows = (targetWords + gridWidth - 1) / gridWidth
        let shader = luminance ? Swag.Shader.of!{IntegerFormatPush, .Compute}(integerLuminanceShader) :
                                 Swag.Shader.of!{IntegerFormatPush, .Compute}(integerFormatShader)
        try .writePackedCompute(shader, bind, gridWidth, rows, device)
    }
}
