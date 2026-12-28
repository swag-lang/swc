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

#[Swag.Shader.Compute(8, 8)]
private func imageSampleRangeShader(push: SampleRangePush)
{
    let cell = Swag.Shader.globalInvocationId()
    let local = Swag.Shader.localInvocationId()
    let lane = local.y * 8 + local.x
    let index = cell.y * push.gridWidth + cell.x
    let half = push.sampleBits == 16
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
        let perWord = 32 / push.sampleBits
        for channel in push.channels
        {
            let at = first + channel
            let word = push.source[at / perWord]
            let sample = (word >> ((at % perWord) * push.sampleBits)) & mask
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

public impl Image
{
    // Returns the finite sample range, including alpha and the nominal interval [0, 1].
    // Cpu and Auto use the native scan. Gpu supports straight packed float formats and
    // reports cancellation as a failure. Empty regions after clipping and nominal integer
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
        if .alphaMode != .Straight or not .pixelFormat.isFloat()
        {
            fail ImageProcessingError{"GPU sample range needs a straight packed floating-point image"}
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

        let bytes = .pixels.toSlice()
        let whole = bytes.count & ~3_u64
        let input = try createImageComputeBuffer(device, (bytes.count + 3) & ~3_u64, bytes[until whole])
        defer releaseImageComputeBuffer(device, input)
        if whole < bytes.count
        {
            var tail: [4] u8
            Slice.copy(tail[until bytes.count - whole], bytes[whole to])
            try device.writeBuffer(input.handle, whole, tail)
        }
        let half = .pixelFormat.bitDepth() == 16
        let bits = half ? 16_u32 : 32_u32
        let sign = half ? 0x8000_u32 : 0x8000_0000_u32
        let mask = half ? 0xFFFF_u32 : Swag.U32.Max
        let nominalMaximum = half ? 0xBC00_u32 : 0xBF80_0000_u32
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
        try compute.dispatchToBuffer(imageSampleRangeShader, result, bind, width, height)
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image sample range was cancelled"}
        }
        let low  = decodedSample(result[0], sign, mask)
        let high = decodedSample(result[1], sign, mask)
        return {half ? halfBitsToFloat(low) : cast #bit(f32, low), half ? halfBitsToFloat(high) : cast #bit(f32, high)}
    }
}
