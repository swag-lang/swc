#global #[Swag.StrictSafety]

using Core

internal enum PackedAdjustment
{
    Gamma
    Contrast
    Lightness
}

private func packedAdjustmentCurve(format: PixelFormat, adjustment: PackedAdjustment, factor: f32)->Array!{u32}
{
    let bits = format.bitDepth()
    let levels = 1_u32 << bits
    let rampFormat = format.isGrayscale() ? (bits == 8 ? PixelFormat.Gray8 : .Gray16) :
                                            (bits == 8 ? PixelFormat.RGB8 : .RGB16)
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

    // Use the ordinary eager implementation for table entries, including the native
    // grayscale luminance and the separate RGB8 truncating path.
    switch adjustment
    {
    case .Gamma:     ramp.gamma(factor)
    case .Contrast:  ramp.contrast(factor)
    case .Lightness: ramp.lightness(factor)
    }

    var table: Array!{u32}
    table.resize(levels)
    for value in levels
    {
        let at = value * channels * sampleBytes
        let color = bits == 8 ? cast(u32, bytes[at]) : cast(u32, Slice.loadAt!{u16}(bytes, at))
        table[value] = color | (value << 16)
    }
    return table
}

internal impl Image
{
    mtd const hasFastByteAdjustment()->bool => .pixelFormat == .RGBA8 or .pixelFormat == .BGRA8

    mtd const checkPackedAdjustmentGpu() fail
    {
        try .checkPixelMapCompute()
        if not .pixelFormat.isNormalizedInteger() or .alphaMode != .Straight
        {
            fail ImageProcessingError{"GPU color adjustment requires plain integer samples with straight alpha"}
        }
    }

    mtd adjustPackedOnHardware(adjustment: PackedAdjustment, factor: f32, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .checkPackedAdjustmentGpu()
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
        try .checkPackedAdjustmentGpu()
        let table = packedAdjustmentCurve(.pixelFormat, adjustment, factor)
        let adjusted = try .mappedPackedCurveGpu(table.toSlice(), device)
        Slice.copy(.pixels.toSlice(), adjusted.pixels.toSlice())
    }
}
