#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Sets alpha using the requested placement and returns the processor that ran the operation.
    //
    // Gpu accepts straight RGBA8, BGRA8, RGBA16, GrayAlpha8, GrayAlpha16, RGBAF16 and RGBAF32.
    // Premultiplied RGBA8, BGRA8, GrayAlpha8, RGBA16 and GrayAlpha16 use native color
    // reassociation. An old alpha of zero gives zero color. The premultiplied 16-bit formats
    // require strict 32-bit floating-point controls.
    // On failure the original pixels and metadata are preserved. A supplied hardware compute
    // device is borrowed.
    mtd setAlpha(value: u8, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .setAlpha(value)
            return .Cpu
        }

        if not .pixelFormat.hasAlpha()
        {
            fail ImageProcessingError{"GPU alpha writes require a packed alpha channel"}
        }
        try .setChannelOnHardware(.Alpha, .Color, value, device)
        return .Gpu
    }

    // Writes the selected channels using the requested placement and returns the processor used.
    //
    // Cpu and Auto use the eager implementation. Gpu supports straight RGB8, BGR8, RGBA8,
    // BGRA8, RGB16 and RGBA16, and alpha-only writes on straight GrayAlpha8 and GrayAlpha16.
    // It uses the format-specific CPU rounding for integer MeanRGB. Straight RGBF16, RGBAF16,
    // RGBF32 and RGBAF32 also support Color and Alpha, including native binary16 NaN rounding.
    // Premultiplied RGBA8, BGRA8, GrayAlpha8, RGBA16 and GrayAlpha16 support copying Color to
    // Alpha alone with the reassociation rules of [[Pixel.Image.setAlpha]].
    mtd setChannel(mode: ChannelMode, value: ChannelValueMode, color: u8, placement: Swag.ComputePlacement,
                   device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .setChannel(mode, value, color)
            return .Cpu
        }

        try .setChannelOnHardware(mode, value, color, device)
        return .Gpu
    }
}

private struct SetChannelsPush
{
    pixels:   Gpu.Canvas.Elements!{u32}
    width:    u32
    height:   u32
    mask:     u32
    color:    u32
    source:   Image.ChannelValueMode
    meanBias: u32
}

private func channelSample(source: Image.ChannelValueMode, color, first, second, third, alpha, meanBias: u32)->u32
{
    // A three-code mean cannot land halfway between integer samples. The native
    // normalized path rounds it, while the straight BGR path truncates it.
    switch source
    {
    case .MinRGB:  return Math.min(first, second, third)
    case .MaxRGB:  return Math.max(first, second, third)
    case .MeanRGB: return (first + second + third + meanBias) / 3
    case .Alpha:   return alpha
    default:       return color
    }
}

#[Swag.Shader.Compute(8, 8)]
private func setChannelsShader(push: SetChannelsPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let word  = push.pixels[index]
    let low   = word & 255
    let mid   = (word >> 8) & 255
    let high  = (word >> 16) & 255

    let sample = channelSample(push.source, push.color, low, mid, high, word >> 24, push.meanBias)
    let repeated = sample * 0x0101_0101_u32
    push.pixels[index] = (word & ~push.mask) | (repeated & push.mask)
}

private struct SetPackedChannelsPush
{
    source:                   Gpu.Canvas.ConstElements!{u32}
    target:                   Gpu.Canvas.Elements!{u32}
    samples, width:           u32
    bits, channels:           u32
    gray, alpha, mask, color: u32
    value:                    Image.ChannelValueMode
    meanBias:                 u32
    halfFloats:               u32
}

private func storedChannelSample(push: SetPackedChannelsPush, index, lanes, mask: u32)->u32
{
    return (push.source[index / lanes] >> ((index % lanes) * push.bits)) & mask
}

#[Swag.Shader.Compute(8, 8)]
private func setPackedChannelsShader(push: SetPackedChannelsPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let lanes = 32 / push.bits
    let start = index * lanes
    if start >= push.samples
    {
        return
    }

    let maxCode = Swag.U32.Max >> (32 - push.bits)
    let original = push.source[index]
    var result = original
    // Each invocation owns one whole word, even if it straddles two pixels.
    for lane in lanes where start + lane < push.samples
    {
        let channel = (start + lane) % push.channels
        let shift = lane * push.bits
        var sample = (original >> shift) & maxCode
        if (push.mask & (1_u32 << channel)) != 0 and (push.alpha != 0 or push.value != .Alpha)
        {
            let first = start + lane - channel
            if push.value == .Color
            {
                sample = push.color
            }
            else if push.value == .Alpha
            {
                sample = storedChannelSample(push, first + push.channels - 1, lanes, maxCode)
            }
            else
            {
                let red = storedChannelSample(push, first, lanes, maxCode)
                let green = push.gray != 0 ? red : storedChannelSample(push, first + 1, lanes, maxCode)
                let blue = push.gray != 0 ? red : storedChannelSample(push, first + 2, lanes, maxCode)
                sample = channelSample(push.value, push.color, red, green, blue, 0, push.meanBias)
            }
        }

        // The native logical write round-trips every binary16 channel and canonicalizes NaNs.
        if push.halfFloats != 0 and (sample & 0x7FFF) > 0x7C00
        {
            sample = (sample & 0x8000) | 0x7E00
        }
        result = (result & ~(maxCode << shift)) | (sample << shift)
    }
    push.target[index] = result
}

impl Image
{
    private mtd setChannelOnHardware(mode: ChannelMode, value: ChannelValueMode, color: u8, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .checkSetChannelsGpu(mode, value)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Changing image channels needs a hardware compute device"}
            }

            try .setChannelGpu(mode, value, color, borrowed)
            return
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .setChannelGpu(mode, value, color, owned)
    }

    private mtd const checkSetChannelsGpu(mode: ChannelMode, value: ChannelValueMode) fail
    {
        if .alphaMode == .Premultiplied and mode == .Alpha and value == .Color
        {
            if .pixelFormat == .GrayAlpha16 or .pixelFormat == .RGBA16
            {
                try .checkPixelMapCompute()
            }
            else
            {
                try .checkPackedAdjustmentGpu(true)
            }
            return
        }
        if .hasFastByteAdjustment()
        {
            try .checkStraightColorCompute()
            return
        }

        try .checkPixelMapCompute()
        if .pixelFormat.isFloat() and not .pixelFormat.isGrayscale() and .alphaMode == .Straight
        {
            if value != .Color and value != .Alpha
            {
                fail ImageProcessingError{"GPU floating-point channel writes support Color and Alpha"}
            }
            return
        }
        if .alphaMode != .Straight or not .pixelFormat.isNormalizedInteger() or
           (.pixelFormat.isGrayscale() and (mode != .Alpha or not .pixelFormat.hasAlpha()))
        {
            fail ImageProcessingError{"GPU channel writes need straight packed integer color or a grayscale alpha destination"}
        }
    }

    internal mtd setChannelGpu(mode: ChannelMode, value: ChannelValueMode, color: u8, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkSetChannelsGpu(mode, value)
        if .alphaMode == .Premultiplied
        {
            if .pixelFormat.bitDepth() == 16
            {
                try .setPremultipliedAlpha16Gpu(color, device)
                return
            }

            var ramp = associatedAdjustmentRamp(.pixelFormat)
            ramp.setAlpha(color)
            let table = associatedAdjustmentTable(ref ramp)
            let adjusted = try .mappedPackedCurveGpu(table.toSlice(), device, byAlpha: true)
            Slice.copy(.pixels.toSlice(), adjusted.pixels.toSlice())
            return
        }
        if not .hasFastByteAdjustment()
        {
            try .setPackedChannelsGpu(mode, value, color, device)
            return
        }

        let blueFirst = .pixelFormat == .BGRA8
        var mask: u32
        if mode & .Red
        {
            mask |= blueFirst ? 0x00FF_0000_u32 : 0x0000_00FF_u32
        }
        if mode & .Green
        {
            mask |= 0x0000_FF00_u32
        }
        if mode & .Blue
        {
            mask |= blueFirst ? 0x0000_00FF_u32 : 0x00FF_0000_u32
        }
        if mode & .Alpha
        {
            mask |= 0xFF00_0000_u32
        }

        // The eager BGRA8 branch truncates the byte mean. The RGBA8 branch writes the
        // rounded logical pixel. A three-byte mean never lies halfway between byte values.
        let push = SetChannelsPush{width: cast(u32, .width), height: cast(u32, .height), mask: mask, color: color,
                                   source: value, meanBias: blueFirst ? 0_u32 : 1_u32}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->SetChannelsPush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{SetChannelsPush}(setChannelsShader), .pixels.toSlice(), bind, push.width, push.height)
    }

    private mtd setPackedChannelsGpu(mode: ChannelMode, value: ChannelValueMode, color: u8, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let floating = .pixelFormat.isFloat()
        let alpha = .pixelFormat.hasAlpha()
        if floating and not alpha and (value == .Alpha or (mode & .RGB) == 0)
        {
            return
        }

        let source = .pixels.toSlice()
        let input = try uploadPackedComputeSource(device, source)
        defer releaseImageComputeBuffer(device, input)

        let gray = .pixelFormat.isGrayscale()
        let bits = .pixelFormat.bitDepth()
        let storedMask = cast(u32, mode)
        var mask = storedMask
        if gray
        {
            mask = 2
        }
        else if .pixelFormat == .BGR8
        {
            mask = (storedMask & ~5_u32) | ((storedMask & 1) << 2) | ((storedMask & 4) >> 2)
        }
        let words = cast(u32, (source.count + 3) / 4)
        let width = Math.min(words, 4096_u32)
        let height = (words + width - 1) / width
        var sample = cast(u32, color) * (bits == 16 ? 257_u32 : 1_u32)
        if floating
        {
            let normalized = cast(f32, color) / 255.0
            sample = bits == 16 ? floatToHalfBits(normalized) : cast #bit(u32, normalized)
        }
        let push = SetPackedChannelsPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                         samples: cast(u32, source.count) / (bits / 8), width: width,
                                         bits: bits, channels: cast(u32, .pixelFormat.channels()),
                                         gray: gray ? 1 : 0, alpha: alpha ? 1 : 0,
                                         mask: mask, color: sample, value: value,
                                         meanBias: .pixelFormat == .BGR8 ? 0 : 1,
                                         halfFloats: floating and bits == 16 ? 1 : 0}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->SetPackedChannelsPush
        {
            var parameters = push
            parameters.target = target
            return parameters
        }
        try .writePackedCompute(Swag.Shader.of!{SetPackedChannelsPush, .Compute}(setPackedChannelsShader), bind, width, height, device)
    }
}
