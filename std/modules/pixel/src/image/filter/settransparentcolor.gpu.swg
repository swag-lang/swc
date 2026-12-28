#global #[Swag.StrictSafety]

using Core

private struct TransparentColorPush
{
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
    replacement:   u32
    straightTable: u32
}

#[Swag.Shader.Compute(8, 8)]
private func setTransparentColorShader(push: TransparentColorPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let pixel = push.pixels[index]
    let alpha = pixel >> 24
    if alpha == 0
    {
        push.pixels[index] = push.replacement
    }
    else if push.straightTable != 0 and alpha != 255
    {
        let first = convertAlphaByte(pixel & 255, alpha, push.straightTable)
        let green = convertAlphaByte((pixel >> 8) & 255, alpha, push.straightTable)
        let third = convertAlphaByte((pixel >> 16) & 255, alpha, push.straightTable)
        push.pixels[index] = first | (green << 8) | (third << 16) | (alpha << 24)
    }
}

private struct TransparentPackedPush
{
    source:            Gpu.Canvas.ConstElements!{u32}
    target:            Gpu.Canvas.Elements!{u32}
    groups, gridWidth: u32
    format:            u32
    replacement:       [4] u32
}

// The eager half path widens and stores every logical sample, including NaNs.
private func storedHalfPair(word: u32)->u32
{
    return floatToHalfBits(halfBitsToFloat(word & 0xFFFF)) | (floatToHalfBits(halfBitsToFloat(word >> 16)) << 16)
}

#[Swag.Shader.Compute(8, 8)]
private func setTransparentPackedShader(push: TransparentPackedPush)
{
    let cell = Swag.Shader.globalInvocationId()
    let group = cell.y * push.gridWidth + cell.x
    if cell.x >= push.gridWidth or group >= push.groups
    {
        return
    }

    switch push.format
    {
    case cast(u32, PixelFormat.GrayAlpha8):
        // Two pixels share the same destination word. A single invocation owns both.
        let source = push.source[group]
        var result = source
        for lane in 2_u32
        {
            let shift = lane * 16
            if (source >> (shift + 8)) & 255 == 0
            {
                result = (result & ~(255_u32 << shift)) | ((push.replacement[0] & 255) << shift)
            }
        }
        push.target[group] = result

    case cast(u32, PixelFormat.GrayAlpha16):
        let source = push.source[group]
        push.target[group] = source >> 16 == 0 ? push.replacement[0] : source

    case cast(u32, PixelFormat.RGBA16), cast(u32, PixelFormat.RGBAF16):
        let at = group * 2
        let rg = push.source[at]
        let ba = push.source[at + 1]
        let half = push.format == cast(u32, PixelFormat.RGBAF16)
        let alpha = ba >> 16
        let zero = half ? alpha & 0x7FFF == 0 : alpha == 0
        push.target[at] = zero ? push.replacement[0] : half ? storedHalfPair(rg) : rg
        push.target[at + 1] = zero ? push.replacement[1] | (ba & 0xFFFF0000) : half ? storedHalfPair(ba) : ba

    case cast(u32, PixelFormat.RGBAF32):
        let at = group * 4
        let alpha = push.source[at + 3]
        let zero = alpha & 0x7FFFFFFF == 0
        for channel in 3_u32
        {
            push.target[at + channel] = zero ? push.replacement[channel] : push.source[at + channel]
        }
        push.target[at + 3] = alpha

    default: break
    }
}

public impl Image
{
    // Replaces fully transparent pixel colors and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts RGBA8, BGRA8 and GrayAlpha8 in either
    // association, plus straight GrayAlpha16, RGBA16, RGBAF16 and RGBAF32.
    // It uses the native packing and straight-alpha conversion. A supplied hardware compute
    // device is borrowed. Success sets the alpha association to Straight. Failure preserves
    // the input pixels and alpha association.
    mtd setTransparentColor(color: Color, placement: Swag.ComputePlacement,
                             device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .setTransparentColor(color)
            return .Cpu
        }

        try .checkTransparentColorGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Assigning transparent colors needs a hardware compute device"}
            }
            try .setTransparentColorOnDevice(color, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .setTransparentColorOnDevice(color, owned)
        }
        return .Gpu
    }
}

impl Image
{
    internal mtd setTransparentColorGpu(color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkTransparentColorGpu()
        try .setTransparentColorOnDevice(color, device)
    }

    private mtd const checkTransparentColorGpu() fail
    {
        if .hasFastByteAdjustment()
        {
            try .checkAlphaGpu()
            return
        }

        try .checkPixelMapCompute()
        if .pixelFormat == .GrayAlpha8
        {
            return
        }
        if .alphaMode == .Straight
        {
            switch .pixelFormat
            {
            case .GrayAlpha16, .RGBA16, .RGBAF16, .RGBAF32: return
            default: break
            }
        }
        fail ImageProcessingError{"GPU transparent color requires a supported packed alpha format"}
    }

    private mtd setTransparentColorOnDevice(color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if .pixelFormat == .GrayAlpha8 and .alphaMode == .Premultiplied
        {
            var sample: [2] u8
            writePixelValue(sample, .GrayAlpha8, .sampleValue(color))
            try .convertGrayAlphaGpu(.Straight, device, ref sample[0])
            .alphaMode = .Straight
            return
        }
        if not .hasFastByteAdjustment()
        {
            try .setTransparentPackedOnDevice(color, device)
            return
        }

        var table: ImageComputeBuffer
        defer if table.handle.id { releaseImageComputeBuffer(device, table) }
        if .alphaMode == .Premultiplied
        {
            table = try createStraightAlphaComputeBuffer(device)
        }

        let push = TransparentColorPush{width: cast(u32, .width), height: cast(u32, .height),
                                        replacement: .transparentColorWord(color), straightTable: table.descriptor.index}
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->TransparentColorPush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{TransparentColorPush}(setTransparentColorShader),
                                        .pixels.toSlice(), bind, push.width, push.height)
        .alphaMode = .Straight
    }

    private mtd setTransparentPackedOnDevice(color: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)

        var replacement: [4] u32
        var value = .sampleValue(color)
        value.a = 0
        writePixelValue(Slice.asMutableBytes(replacement), .pixelFormat, value)
        let pixels = cast(u32, .width) * cast(u32, .height)
        let groups = .pixelFormat == .GrayAlpha8 ? (pixels + 1) / 2 : pixels
        let width = Math.min(groups, 4096_u32)
        let height = (groups + width - 1) / width
        let push = TransparentPackedPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                          groups: groups, gridWidth: width, format: cast(u32, .pixelFormat), replacement: replacement}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->TransparentPackedPush
        {
            var parameters = push
            parameters.target = target
            return parameters
        }
        try .writePackedCompute(Swag.Shader.of!{TransparentPackedPush, .Compute}(setTransparentPackedShader), bind, width, height, device)
    }
}
