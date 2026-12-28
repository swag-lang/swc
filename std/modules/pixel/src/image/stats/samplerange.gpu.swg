#global #[Swag.StrictSafety]

using Core

private struct SampleRangePush
{
    source:            Gpu.Canvas.ConstElements!{u32}
    result:            Gpu.Canvas.Elements!{u32}
    sourceWidth:       u32
    left, bottom:      u32
    areaWidth:         u32
    pixels:            u32
    gridWidth:         u32
    channels:          u32
    sampleBits:        u32
    nominalMaximum:    u32
}

private groupshared var rangeMinima: [64] u32
private groupshared var rangeMaxima: [64] u32

// Maps a float encoding to an ordered word for exact integer min/max, without doing float arithmetic.
private func orderedSample(sample, sign, mask: u32)->u32
{
    return (sample & sign) == 0 ? sample | sign : ~sample & mask
}

private func decodedSample(ordered, sign, mask: u32)->u32
{
    return (ordered & sign) == 0 ? ~ordered & mask : ordered & ~sign
}

private func readRangeSample(push: SampleRangePush, index: u32)->u32
{
    if push.sampleBits == 16
    {
        return (push.source[index / 2] >> ((index & 1) * 16)) & 0xFFFF
    }
    return push.source[index]
}

private func wideRangeSample(push: SampleRangePush, index: u32)->u32
{
    let sample = readRangeSample(push, index)
    return push.sampleBits == 16 ? cast #bit(u32, halfBitsToFloat(sample)) : sample
}

private func unassociatedRangeSample(sample, alpha: u32)->u32
{
    // Nonfinite colors are omitted. Zero, negative and NaN alpha clear the
    // colors on the host. A positive infinite alpha leaves zero or NaN.
    if alpha == 0 or alpha >= 0x7F80_0000 or (sample & 0x7FFF_FFFF) >= 0x7F80_0000
    {
        return 0
    }
    if alpha == 0x3F80_0000
    {
        return sample
    }
    return divideFiniteFloatBits(sample, alpha)
}

private func reduceSampleRange!{Associated: bool}(push: SampleRangePush)
{
    let cell = Swag.Shader.globalInvocationId()
    let local = Swag.Shader.localInvocationId()
    let lane = local.y * 8 + local.x
    let index = cell.y * push.gridWidth + cell.x
    let half = push.sampleBits == 16 and not Associated
    let mask = half ? 0xFFFF_u32 : Swag.U32.Max
    let sign = half ? 0x8000_u32 : 0x8000_0000_u32
    let infinity = half ? 0x7C00_u32 : 0x7F80_0000_u32
    var minimum = sign
    var maximum = push.nominalMaximum
    if cell.x < push.gridWidth and index < push.pixels
    {
        let x = push.left + index % push.areaWidth
        let y = push.bottom + index / push.areaWidth
        let first = (y * push.sourceWidth + x) * push.channels
        let colors = push.channels - 1
        let alpha = Associated ? wideRangeSample(push, first + colors) : 0_u32
        for channel in push.channels
        {
            var sample: u32
            if Associated
            {
                sample = channel == colors ? alpha : unassociatedRangeSample(wideRangeSample(push, first + channel), alpha)
            }
            else
            {
                sample = readRangeSample(push, first + channel)
            }
            if (sample & ~sign) < infinity
            {
                let value = orderedSample(sample, sign, mask)
                minimum = Swag.min(minimum, value)
                maximum = Swag.max(maximum, value)
            }
        }
    }

    rangeMinima[lane] = minimum
    rangeMaxima[lane] = maximum
    Swag.Shader.workgroupBarrier()
    var stride = 32_u32
    while stride != 0
    {
        if lane < stride
        {
            rangeMinima[lane] = Swag.min(rangeMinima[lane], rangeMinima[lane + stride])
            rangeMaxima[lane] = Swag.max(rangeMaxima[lane], rangeMaxima[lane + stride])
        }
        Swag.Shader.workgroupBarrier()
        stride /= 2
    }
    if lane == 0
    {
        discard Swag.Shader.atomicMin(ref push.result[0], rangeMinima[0])
        discard Swag.Shader.atomicMax(ref push.result[1], rangeMaxima[0])
    }
}

#[Swag.Shader.Compute(8, 8)]
private func imageSampleRangeShader(push: SampleRangePush)
{
    reduceSampleRange!{false}(push)
}

#[Swag.Shader.Compute(8, 8)]
private func imageAssociatedSampleRangeShader(push: SampleRangePush)
{
    reduceSampleRange!{true}(push)
}

public impl Image
{
    // Returns the finite sample range, including alpha and the nominal interval [0, 1].
    // Cpu and Auto use the native scan. Gpu supports packed float formats with either
    // alpha association and reports cancellation as a failure. Premultiplied samples
    // are divided by alpha with native binary32 rounding. Empty regions and nominal integer
    // ranges return the constant result on Cpu without opening a device.
    mtd const sampleRange(region: Math.Rectangle, placement: Swag.ComputePlacement,
                          device: maybe *Gpu.VulkanDevice = null)->struct { minimum, maximum: f32, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu or not .isValid() or not .pixelFormat.isFloat()
        {
            let expected = .sampleRange(region)
            return {expected.minimum, expected.maximum, .Cpu}
        }
        let area = countedRegion(me, region)
        if area.width == 0 or area.height == 0
        {
            return {0, 1, .Cpu}
        }
        try .checkSampleRangeGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image sample range needs a hardware compute device"}
            }
            let result = try .sampleRangeGpu(region, borrowed)
            return {result.minimum, result.maximum, .Gpu}
        }
        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        let result = try .sampleRangeGpu(region, owned)
        return {result.minimum, result.maximum, .Gpu}
    }
}

impl Image
{
    private mtd const checkSampleRangeGpu() fail
    {
        try .checkPixelMapCompute()
        if not .pixelFormat.isFloat()
        {
            fail ImageProcessingError{"GPU sample range needs a packed floating-point image"}
        }
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image sample range was cancelled"}
        }
    }

    internal mtd const sampleRangeGpu(region: Math.Rectangle, device: Gpu.IDevice)->struct { minimum, maximum: f32 } fail
        where waits
    {
        try .checkSampleRangeGpu()
        let area = countedRegion(me, region)
        if area.width == 0 or area.height == 0
        {
            return {0, 1}
        }

        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        let associated = .alphaMode == .Premultiplied and .pixelFormat.hasAlpha()
        let bits = cast(u32, .pixelFormat.bitDepth())
        let halfRange = bits == 16 and not associated
        let sign = halfRange ? 0x8000_u32 : 0x8000_0000_u32
        let mask = halfRange ? 0xFFFF_u32 : Swag.U32.Max
        let nominalMaximum = halfRange ? 0xBC00_u32 : 0xBF80_0000_u32
        let pixels = cast(u32, area.width) * cast(u32, area.height)
        let width  = Swag.min(4096_u32, pixels)
        let height = (pixels + width - 1) / width
        let source = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
        let dimensions = SampleRangePush{source: source, sourceWidth: cast(u32, .width), left: cast(u32, area.x),
                                          bottom: cast(u32, .height - area.y - area.height), areaWidth: cast(u32, area.width),
                                          pixels: pixels, gridWidth: width, channels: cast(u32, .bytesPerPixel) * 8 / bits,
                                          sampleBits: bits, nominalMaximum: nominalMaximum}
        let bind = func|dimensions|(output: Gpu.Canvas.Elements!{u32})->SampleRangePush
        {
            var args = dimensions
            args.result = output
            return args
        }
        var result = [sign, nominalMaximum]
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let shader = associated ? Swag.Shader.of!{SampleRangePush, .Compute}(imageAssociatedSampleRangeShader) :
                                  Swag.Shader.of!{SampleRangePush, .Compute}(imageSampleRangeShader)
        try compute.dispatchBuffer(shader, result, bind, width, height)
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image sample range was cancelled"}
        }
        let low  = decodedSample(result[0], sign, mask)
        let high = decodedSample(result[1], sign, mask)
        return {halfRange ? halfBitsToFloat(low) : cast #bit(f32, low), halfRange ? halfBitsToFloat(high) : cast #bit(f32, high)}
    }
}
