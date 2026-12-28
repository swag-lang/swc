#global #[Swag.StrictSafety]

using Core

internal enum PackedAdjustment
{
    Gamma
    Contrast
    Lightness
}

internal func packedAdjustmentRamp(format: PixelFormat)->Image
{
    let bits = format.bitDepth()
    let levels = 1_u32 << bits
    let blueFirst = format == .BGR8 or format == .BGRA8
    let rampFormat = format.isGrayscale() ? (bits == 8 ? PixelFormat.Gray8 : .Gray16) :
                                            (bits == 16 ? .RGB16 : blueFirst ? .BGR8 : .RGB8)
    var ramp = Image.create(cast(s32, levels), 1, rampFormat)
    let bytes = ramp.pixels.toSlice()
    let channels = cast(u32, rampFormat.channels())
    let sampleBytes = bits / 8
    for value in levels
    {
        for channel in channels
        {
            let at = (value * channels + channel) * sampleBytes
            if bits == 8
            {
                bytes[at] = cast(u8, value)
            }
            else
            {
                Slice.storeAt(bytes, at, cast(u16, value))
            }
        }
    }

    return #move ramp
}

internal func packedAdjustmentTable(ramp: *const Image, perChannel = false)->Array!{u32}
{
    let bits = ramp.pixelFormat.bitDepth()
    let bytes = ramp.pixels.toSlice()
    let channels = cast(u32, ramp.pixelFormat.channels())
    let curves = perChannel ? channels : 1_u32
    let sampleBytes = bits / 8
    let levels = 1_u32 << bits
    var table: Array!{u32}
    table.resize(levels * curves)
    for channel in curves
    {
        for value in levels
        {
            let at = (value * channels + channel) * sampleBytes
            let color = bits == 8 ? cast(u32, bytes[at]) : cast(u32, Slice.loadAt!{u16}(bytes, at))
            table[channel * levels + value] = color | (value << 16)
        }
    }
    return table
}

internal func associatedAdjustmentRamp(format: PixelFormat)->Image
{
    var ramp = Image.create(256, 256, format, alphaMode: .Premultiplied)
    let bytes = ramp.pixels.toSlice()
    let channels = cast(u32, format.channels())
    for pixel in 256_u32 * 256
    {
        let gray = cast(u8, pixel & 255)
        let at = pixel * channels
        for channel in channels - 1
        {
            bytes[at + channel] = gray
        }
        bytes[at + channels - 1] = cast(u8, pixel >> 8)
    }
    return #move ramp
}

internal func associatedAdjustmentTable(ramp: *const Image, perChannel = false)->Array!{u32}
{
    const Samples = 256_u32 * 256
    let bytes = ramp.pixels.toSlice()
    let channels = cast(u32, ramp.pixelFormat.channels())
    let curves = perChannel ? channels - 1 : 1_u32
    var colors: Array!{u32}
    colors.resize(Samples * curves)
    for channel in curves
    {
        for index in Samples
        {
            let at = index * channels
            let alpha = cast(u32, bytes[at + channels - 1])
            colors[channel * Samples + index] = cast(u32, bytes[at + channel]) | (alpha << 16)
        }
    }
    return #move colors
}

private func packedAdjustmentCurve(format: PixelFormat, adjustment: PackedAdjustment, factor: f32, associated: bool)->Array!{u32}
{
    var ramp = associated ? associatedAdjustmentRamp(format) : packedAdjustmentRamp(format)
    // Use the ordinary eager implementation for table entries, including the native
    // grayscale luminance and the separate RGB8 truncating path.
    switch adjustment
    {
    case .Gamma:     ramp.gamma(factor)
    case .Contrast:  ramp.contrast(factor)
    case .Lightness: ramp.lightness(factor)
    }

    return associated ? associatedAdjustmentTable(ref ramp) : packedAdjustmentTable(ref ramp)
}

internal impl Image
{
    mtd const hasFastByteAdjustment()->bool => .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8

    mtd const checkPackedAdjustmentGpu(allowAssociated = false) fail
    {
        try .checkPixelMapCompute()
        let associated = allowAssociated and .pixelFormat.bitDepth() == 8 and .pixelFormat.hasAlpha()
        if not .pixelFormat.isNormalizedInteger() or (.alphaMode != .Straight and not associated)
        {
            fail ImageProcessingError{"GPU color adjustment does not support this packed format and alpha association"}
        }
    }

    mtd adjustPackedOnHardware(adjustment: PackedAdjustment, factor: f32, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .checkPackedAdjustmentGpu(true)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image color adjustment needs a hardware compute device"}
            }
            try .adjustPackedGpu(adjustment, factor, borrowed)
            return
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .adjustPackedGpu(adjustment, factor, owned)
    }

    mtd adjustPackedGpu(adjustment: PackedAdjustment, factor: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkPackedAdjustmentGpu(true)
        let associated = .alphaMode == .Premultiplied
        let table = packedAdjustmentCurve(.pixelFormat, adjustment, factor, associated)
        let adjusted = try .mappedPackedCurveGpu(table.toSlice(), device, byAlpha: associated)
        Slice.copy(.pixels.toSlice(), adjusted.pixels.toSlice())
    }
}
