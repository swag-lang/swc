#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

private struct FloatHalfPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    sourceWidth, width: u32
    gridWidth, sampleCount, wordCount: u32
    channels, samplesPerWord: u32
}

private func readHalfFloatBits(input: Gpu.Canvas.ConstElements!{u32}, sample: u32, packed: bool)->u32
{
    return packed ? (input[sample / 2] >> ((sample % 2) * 16)) & 0xFFFF : input[sample]
}

private func readHalfFloatBox(push: FloatHalfPush, first, row: u32, packed: bool)->U32x4
{
    return [readHalfFloatBits(push.source, first, packed), readHalfFloatBits(push.source, first + push.channels, packed),
            readHalfFloatBits(push.source, first + row, packed), readHalfFloatBits(push.source, first + row + push.channels, packed)]
}

private func validHalfFloatBox(bits: U32x4, packed, alpha: bool)->bool
{
    let sign = packed ? 0x8000_u32 : 0x80000000_u32
    let magnitude = bits & splat(~sign)
    if alpha
    {
        let one = packed ? 0x3C00_u32 : 0x3F800000_u32
        let nonnegative = (bits & splat(sign)) == splat(0_u32)
        return allTrue(magnitude <= splat(one)) and allTrue(nonnegative | (magnitude == splat(0_u32)))
    }

    // Binary16 samples must be finite. For binary32, four samples at the largest
    // permitted magnitude still sum to a finite binary32 value in the native order.
    let largest = packed ? 0x7BFF_u32 : 0x7E7FFFFF_u32
    return allTrue(magnitude <= splat(largest))
}

private func unpackHalfFloatBox(bits: U32x4, packed: bool)->F32x4
{
    return packed ? cast(F32x4, [halfBitsToFloat(bits.x), halfBitsToFloat(bits.y),
                                halfBitsToFloat(bits.z), halfBitsToFloat(bits.w)]) : cast #bit(F32x4, bits)
}

private func averageFourHalfFloats(box: F32x4)->f32
{
    return (box.x + box.y + box.z + box.w) * 0.25_f32
}

// Normalize the hidden bit of a nonzero, finite binary32 magnitude, including subnormals.
private func unpackHalfFloatSignificand(magnitude: u32)->struct { significand: u32, exponent: s32 }
{
    let exponent = magnitude >> 23
    let bits = magnitude & 0x7FFFFF
    if exponent != 0
    {
        return {bits | 0x800000, cast(s32, exponent) - 127}
    }
    let shift = Swag.leadingZeros(bits) - 8
    return {bits << shift, -126 - cast(s32, shift)}
}

// Computes the round-to-nearest-even quotient for a finite numerator and positive finite divisor.
private func divideHalfFloatBits(numerator, divisor: u32)->u32
{
    let sign = numerator & 0x80000000
    let magnitude = numerator & 0x7FFFFFFF
    if magnitude == 0
    {
        return sign
    }

    var left = unpackHalfFloatSignificand(magnitude)
    let right = unpackHalfFloatSignificand(divisor)
    var exponent = left.exponent - right.exponent
    if left.significand < right.significand
    {
        left.significand <<= 1
        exponent -= 1
    }

    if exponent > 127
    {
        return sign | 0x7F800000
    }
    if exponent < -150
    {
        return sign
    }
    if exponent == -150
    {
        // Exactly half the smallest subnormal rounds to signed zero.
        return sign | (left.significand == right.significand ? 0_u32 : 1_u32)
    }

    // Consume up to eight quotient bits per step. The remainder is below 2^24.
    var fraction = cast(u32, exponent < -126 ? exponent + 149 : 23)
    var quotient = 1_u32
    var remainder = left.significand - right.significand
    while fraction != 0
    {
        let step = fraction < 8 ? fraction : 8_u32
        let scaled = remainder << step
        let next = scaled / right.significand
        remainder = scaled - next * right.significand
        quotient = (quotient << step) | next
        fraction -= step
    }
    let twice = 2 * remainder
    if twice > right.significand or (twice == right.significand and (quotient & 1) != 0)
    {
        quotient += 1
    }

    // A significand carry rounds into the next exponent, including the first normal value.
    return sign | (exponent < -126 ? quotient : (cast(u32, exponent + 126) << 23) + quotient)
}

private func invalidHalfFloatSample(push: FloatHalfPush)->u32
{
    discard Swag.Shader.atomicOr(ref push.target[push.wordCount], 1)
    return 0
}

private func averageHalfFloatSample!{Straight: bool}(push: FloatHalfPush, sample: u32, packed: bool)->u32
{
    let pixel = sample / push.channels
    let channel = sample % push.channels
    let x = pixel % push.width
    let y = pixel / push.width
    let row = push.sourceWidth * push.channels
    let first = (2 * y * push.sourceWidth + 2 * x) * push.channels
    let alpha = Straight and channel == push.channels - 1
    let bits = readHalfFloatBox(push, first + channel, row, packed)
    if not validHalfFloatBox(bits, packed, alpha)
    {
        return invalidHalfFloatSample(push)
    }

    let box = unpackHalfFloatBox(bits, packed)
    var value: f32
    if Straight and not alpha
    {
        let alphaBits = readHalfFloatBox(push, first + push.channels - 1, row, packed)
        if not validHalfFloatBox(alphaBits, packed, true)
        {
            return invalidHalfFloatSample(push)
        }
        let weights = unpackHalfFloatBox(alphaBits, packed)
        let coverage = cast #bit(u32, averageFourHalfFloats(weights))
        if (coverage & 0x7FFFFFFF) != 0
        {
            let weighted = cast #bit(u32, averageFourHalfFloats(box * weights))
            value = cast #bit(f32, divideHalfFloatBits(weighted, coverage))
        }
    }
    else
    {
        value = averageFourHalfFloats(box)
    }
    if channel == 0 and push.channels <= 2
    {
        // Native gray storage applies Rec. 709 even when the three logical channels agree.
        value = pixelLuminance({value, value, value, 1})
    }
    return packed ? floatToHalfBits(value) : cast #bit(u32, value)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func halveFloatingImage!{Straight: bool}(push: FloatHalfPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    if word >= push.wordCount
    {
        return
    }

    let first = word * push.samplesPerWord
    let packed = push.samplesPerWord == 2
    var output: u32
    for lane in push.samplesPerWord
    {
        let sample = first + lane
        if sample < push.sampleCount
        {
            output |= averageHalfFloatSample!{Straight}(push, sample, packed) << (16 * lane)
        }
    }
    push.target[word] = output
}

internal func supportsHalfFloatDevice(device: Gpu.IDevice)->bool
{
    let caps = device.features()
    return caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve
}

impl Image
{
    internal mtd const halveFloatOnDevice(device: Gpu.IDevice)->Image fail
        where waits
    {
        if not supportsHalfFloatDevice(device)
        {
            fail ImageProcessingError{"GPU float half-size filtering needs strict 32-bit floating-point controls"}
        }
        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)

        var result = .createSimilar(.width / 2, .height / 2)
        let resultBytes = result.byteCount
        let rounded = (resultBytes + 3) & ~3_u64
        let words = cast(u32, rounded / 4)
        let gridWidth = Math.min(words, 4096_u32)
        let gridHeight = (words + gridWidth - 1) / gridWidth
        let sampleBytes = .pixelFormat.bitDepth() / 8
        let push = FloatHalfPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                 sourceWidth: cast(u32, .width), width: cast(u32, result.width),
                                 gridWidth: gridWidth, sampleCount: cast(u32, resultBytes / sampleBytes),
                                 wordCount: words, channels: cast(u32, .pixelFormat.channels()), samplesPerWord: 4 / sampleBytes}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->FloatHalfPush
        {
            var args = push
            args.target = target
            return args
        }

        // The last output word starts at zero and reports invalid samples from the filter.
        // Keep the entire destination private until the readback and domain check succeed.
        result.pixels.resize(rounded + 4)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let straight = .pixelFormat.hasAlpha() and .alphaMode == .Straight
        let shader = straight ? Swag.Shader.of!{FloatHalfPush, .Compute}(halveFloatingImage!{true}) :
                                Swag.Shader.of!{FloatHalfPush, .Compute}(halveFloatingImage!{false})
        try compute.dispatchWriteBytes(shader, result.pixels.toSlice(), bind, gridWidth, gridHeight)
        if Slice.loadAt!{u32}(result.pixels.toSlice(), rounded) != 0
        {
            fail ImageProcessingError{"GPU float half-size filtering needs finite inputs, binary32 magnitudes at most F32.Max / 4 and straight alpha in [0, 1]"}
        }
        result.pixels.resize(resultBytes)
        return #move result
    }
}
