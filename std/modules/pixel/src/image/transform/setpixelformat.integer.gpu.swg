#global #[Swag.StrictSafety]

using Core

private struct IntegerFormatPush
{
    source:                    Gpu.Canvas.ConstElements!{u32}
    target:                    Gpu.Canvas.Elements!{u32}
    samples, gridWidth:        u32
    sourceChannels, targetChannels: u32
    sourceBits, targetBits:    u32
    swapColors:                u32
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

    let sample = pixel * push.sourceChannels + sourceChannel
    let perWord = 32 / push.sourceBits
    let word = push.source[sample / perWord]
    let value = (word >> ((sample % perWord) * push.sourceBits)) & ((1_u32 << push.sourceBits) - 1)
    if push.sourceBits == push.targetBits
    {
        return value
    }

    // One byte interval is exactly 257 steps at 16 bits. Division by 257 has
    // no half-way integer tie and gives the same nearest byte as the CPU store.
    return push.sourceBits == 8 ? value * 257 : (value + 128) / 257
}

#[Swag.Shader.Compute(8, 8)]
private func integerFormatShader(push: IntegerFormatPush)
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
            let value = readIntegerFormatSample(push, sample / push.targetChannels, sample % push.targetChannels)
            packed |= value << (lane * push.targetBits)
        }
    }
    push.target[word] = packed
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
        let push = IntegerFormatPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input),
                                     samples: cast(u32, .byteCount) * 8 / toBits, gridWidth: gridWidth,
                                     sourceChannels: cast(u32, source.bytesPerPixel) * 8 / fromBits,
                                     targetChannels: cast(u32, .bytesPerPixel) * 8 / toBits,
                                     sourceBits: fromBits, targetBits: toBits,
                                     swapColors: sourceBlueFirst != targetBlueFirst ? 1_u32 : 0_u32}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->IntegerFormatPush
        {
            var args = push
            args.target = target
            return args
        }

        let rows = (targetWords + gridWidth - 1) / gridWidth
        try .writePackedCompute(Swag.Shader.of!{IntegerFormatPush, .Compute}(integerFormatShader), bind, gridWidth, rows, device)
    }
}
