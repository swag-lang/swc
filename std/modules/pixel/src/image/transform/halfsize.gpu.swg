#global #[Swag.StrictSafety]

using Core

private struct ByteHalfPush
{
    source:      Gpu.Canvas.ConstElements!{u32}
    target:      Gpu.Canvas.Elements!{u32}
    sourceWidth: u32
    width:       u32
    height:      u32
    straight:    u32
}

private func averageStoredBytePixels(a, b, c, d: u32)->u32
{
    // Give each byte sum sixteen bits so its carry stays in the same lane.
    const Lanes = 0x00FF00FF_u32
    let low  = (a & Lanes) + (b & Lanes) + (c & Lanes) + (d & Lanes)
    let high = ((a >> 8) & Lanes) + ((b >> 8) & Lanes) + ((c >> 8) & Lanes) + ((d >> 8) & Lanes)
    return ((low >> 2) & Lanes) | (((high >> 2) & Lanes) << 8)
}

private func averageStraightBytePixels(a, b, c, d: u32)->u32
{
    let alphaA = a >> 24
    let alphaB = b >> 24
    let alphaC = c >> 24
    let alphaD = d >> 24
    let coverage = alphaA + alphaB + alphaC + alphaD
    if coverage == 0
    {
        return 0
    }

    // Average alpha separately. Weight color by alpha before rounding any sample.
    var result = ((coverage + 2) / 4) << 24
    for channel in 3_u32
    {
        let shift = channel * 8
        let sum = ((a >> shift) & 255) * alphaA + ((b >> shift) & 255) * alphaB +
                  ((c >> shift) & 255) * alphaC + ((d >> shift) & 255) * alphaD
        result |= ((sum + coverage / 2) / coverage) << shift
    }
    return result
}

#[Swag.Shader.Compute(8, 8)]
private func halveByteImage(push: ByteHalfPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let first  = (cell.y * push.sourceWidth + cell.x) * 2
    let second = first + push.sourceWidth
    let source = push.source.items()
    let a = source[first]
    let b = source[first + 1]
    let c = source[second]
    let d = source[second + 1]
    push.target[cell.y * push.width + cell.x] = push.straight != 0 ? averageStraightBytePixels(a, b, c, d) :
                                                                  averageStoredBytePixels(a, b, c, d)
}

private struct PackedHalfPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    sourceWidth, width: u32
    gridWidth, sampleCount: u32
    channels, bits: u32
    rounding, straight: u32
}

private func readHalfSample(source: Gpu.Canvas.ConstElements!{u32}, index, lanes, bits, mask: u32)->u32
{
    return (source[index / lanes] >> ((index % lanes) * bits)) & mask
}

private func averagePackedHalfSample(push: PackedHalfPush, sample, lanes, mask: u32)->u32
{
    let pixel = sample / push.channels
    let channel = sample % push.channels
    let x = pixel % push.width
    let y = pixel / push.width
    let first = ((2 * y * push.sourceWidth + 2 * x) * push.channels)
    let row = push.sourceWidth * push.channels
    var samples, alpha: [4] u32
    var sum, coverage: u32
    for i in 4_u32
    {
        let start = first + (i / 2) * row + (i % 2) * push.channels
        samples[i] = readHalfSample(push.source, start + channel, lanes, push.bits, mask)
        sum += samples[i]
        if push.straight != 0 and channel + 1 != push.channels
        {
            alpha[i] = readHalfSample(push.source, start + push.channels - 1, lanes, push.bits, mask)
            coverage += alpha[i]
        }
    }

    if push.straight == 0 or channel + 1 == push.channels
    {
        return (sum + push.rounding) / 4
    }
    if coverage == 0
    {
        return 0
    }

    // One product of two 16-bit samples fits in u32. Split each product before
    // summing so neither a 64-bit accumulator nor float rounding is needed.
    var quotient, remainder: u32
    for i in 4_u32
    {
        let weighted = samples[i] * alpha[i]
        quotient += weighted / coverage
        remainder += weighted % coverage
    }
    return quotient + (remainder + coverage / 2) / coverage
}

#[Swag.Shader.Compute(8, 8)]
private func halvePackedIntegerImage(push: PackedHalfPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    let lanes = 32 / push.bits
    let first = word * lanes
    if first >= push.sampleCount
    {
        return
    }

    let mask = (1_u32 << push.bits) - 1
    var packed: u32
    for lane in lanes
    {
        let sample = first + lane
        if sample < push.sampleCount
        {
            packed |= averagePackedHalfSample(push, sample, lanes, mask) << (lane * push.bits)
        }
    }
    push.target[word] = packed
}

// Uploads the packed source without copying the complete image into padded host memory.
internal func uploadHalfSource(device: Gpu.IDevice, source: [..] const u8)->ImageComputeBuffer fail
{
    let aligned = source.count & ~3_u64
    let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned], .Storage)
    defer #fail releaseImageComputeBuffer(device, input)
    if aligned < source.count
    {
        var tail: [4] u8
        Slice.copy(tail[until source.count - aligned], source[aligned to])
        try device.writeBuffer(input.handle, aligned, tail)
    }
    return input
}

public impl Image
{
    // Halves the image with a 2-by-2 box filter and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts all packed 8-bit and 16-bit
    // integer formats. It also accepts RGBF16/RGBF32 and RGBAF16/RGBAF32
    // on devices with strict binary32 controls. If supplied, the hardware device is borrowed.
    // Both dimensions must be at least two. The last stored row or column of an odd extent
    // is omitted. RGB8, BGR8 and premultiplied RGBA8/BGRA8 round down, matching the CPU.
    // Straight samples average color with alpha weights. Other integer results can differ
    // from the CPU by one stored sample unit at rounding ties.
    // Floating samples used by the filter must be finite, and binary32 magnitudes may be at most
    // one quarter of the largest finite binary32 value. This bounds all intermediate additions.
    // Straight alpha must be in [0, 1]. The GPU uses correctly rounded division to match the
    // native conversion back to straight color, leaving fully transparent pixels black. Rounding
    // that quotient takes up to three integer word divisions per color sample. Every float mode
    // reads back one validation word with the image.
    // GPU float results match the native operation bit for bit with round-to-nearest-even,
    // preserved subnormals and signed zeros. Binary16 is decoded and rounded in integer words.
    // Failure leaves the previous image intact.
    mtd halve(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .halve()
            return .Cpu
        }

        var result = try .halvedOnHardware(device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Returns a halved copy and the compute placement used, with source metadata.
    // See the fallible [[Pixel.Image.halve]] overload for the precision and device contract.
    mtd const halved(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.halved(), .Cpu}
        }

        var result = try .halvedOnHardware(device)
        result.metadata = .metadata
        return {#move result, .Gpu}
    }
}

impl Image
{
    private mtd const checkHalfCompute() fail
    {
        try .checkPixelMapCompute()
        if not .pixelFormat.isNormalizedInteger() and not supportsHalfFloatFormat(.pixelFormat)
        {
            fail ImageProcessingError{"GPU half-size filtering accepts packed integers, RGB and RGBA floats"}
        }
        if .width < 2 or .height < 2
        {
            fail ImageProcessingError{"GPU half-size filtering needs at least two rows and columns"}
        }
    }

    private mtd const halvedOnHardware(device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        try .checkHalfCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image half-size filtering needs a hardware compute device"}
            }
            return try .halveOnDevice(borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .halveOnDevice(owned)
    }

    internal mtd const halvedIntegerGpu(device: Gpu.IDevice)->Image fail
        where waits
    {
        return try .halveOnDevice(device)
    }

    internal mtd const halveOnDevice(device: Gpu.IDevice)->Image fail
        where waits
    {
        try .checkHalfCompute()
        if .pixelFormat.isFloat()
        {
            return try .halveFloatOnDevice(device)
        }
        if .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8
        {
            return try .halveBytesOnDevice(device)
        }
        return try .halvePackedOnDevice(device)
    }

    private mtd const halveBytesOnDevice(device: Gpu.IDevice)->Image fail
        where waits
    {
        var result = .createSimilar(.width / 2, .height / 2)
        let push = ByteHalfPush{sourceWidth: cast(u32, .width), width: cast(u32, result.width), height: cast(u32, result.height),
                               straight: .alphaMode == .Straight ? 1_u32 : 0_u32}
        let bind = func|push|(source: Gpu.Canvas.ConstElements!{u32}, target: Gpu.Canvas.Elements!{u32})->ByteHalfPush
        {
            var args = push
            args.source = source
            args.target = target
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchTransformBytes(Swag.Shader.of!{ByteHalfPush}(halveByteImage), .pixels.toSlice(), result.pixels.toSlice(),
                                           bind, push.width, push.height)
        return #move result
    }

    private mtd const halvePackedOnDevice(device: Gpu.IDevice)->Image fail
        where waits
    {
        let input = try uploadHalfSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)

        var result = .createSimilar(.width / 2, .height / 2)
        let words = cast(u32, (result.byteCount + 3) / 4)
        let gridWidth = Math.min(words, 4096_u32)
        let rows = (words + gridWidth - 1) / gridWidth
        let bits = .pixelFormat.bitDepth()
        let channels = cast(u32, .pixelFormat.channels())
        let rgb8 = .pixelFormat == .RGB8 or .pixelFormat == .BGR8
        let push = PackedHalfPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                  sourceWidth: cast(u32, .width), width: cast(u32, result.width),
                                  gridWidth: gridWidth, sampleCount: cast(u32, result.byteCount / (bits / 8)),
                                  channels: channels, bits: bits, rounding: rgb8 ? 0 : 2,
                                  straight: .pixelFormat.hasAlpha() and .alphaMode == .Straight ? 1 : 0}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->PackedHalfPush
        {
            var args = push
            args.target = target
            return args
        }

        try result.writePackedCompute(Swag.Shader.of!{PackedHalfPush, .Compute}(halvePackedIntegerImage), bind, gridWidth, rows, device)
        return #move result
    }
}
