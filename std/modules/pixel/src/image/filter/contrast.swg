#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Scales the contrast of the color channels around mid gray.
    //
    // `factor` is clamped to [-1, 1]: zero leaves the image unchanged, -1 flattens it to mid
    // gray, and positive values increase contrast. Alpha is unchanged.
    mtd contrast(factor: f32 = 0.5)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let level = imageContrastLevel(factor)
        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            var context = level
            .transformLogicalPixels(ref context)
            {
                let adjustment = deref cast(*const f32, unwrap userData)
                value.r = (value.r - 0.5) * adjustment + 0.5
                value.g = (value.g - 0.5) * adjustment + 0.5
                value.b = (value.b - 0.5) * adjustment + 0.5
            }

            return
        }

        let channelLut = contrastColorTable(level)
        .applyColorLuts(ref channelLut, ref channelLut, ref channelLut)
    }

    // Adjusts image contrast and returns the compute placement used.
    //
    // Cpu and Auto use the eager [[Pixel.Image.contrast]] implementation. Gpu requires a compatible
    // hardware adapter. It supports straight packed integer images and premultiplied
    // RGBA8, BGRA8 and GrayAlpha8 within the compute extent limits.
    // The operation borrows `device` for the call if supplied. Failure leaves image bytes unchanged.
    mtd contrast(factor: f32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .contrast(factor)
            return .Cpu
        }

        if not .hasFastByteAdjustment() or .alphaMode == .Premultiplied
        {
            try .adjustPackedOnHardware(.Contrast, factor, device)
            return .Gpu
        }

        let table = imageContrastColorTable(factor)
        try .applyColorTableOnHardware(ref table, device)
        return .Gpu
    }
}

impl Image
{
    internal mtd contrastGpu(factor: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if not .hasFastByteAdjustment() or .alphaMode == .Premultiplied
        {
            try .adjustPackedGpu(.Contrast, factor, device)
            return
        }

        let table = imageContrastColorTable(factor)
        try .applyColorTableGpu(device, ref table)
    }
}

internal func imageContrastColorTable(factor: f32)->[256] u8 => contrastColorTable(imageContrastLevel(factor))

private func imageContrastLevel(factor: f32)->f32 => Math.clamp(factor, -1.0, 1.0) + 1.0

private func contrastColorTable(level: f32)->[256] u8
{
    var result: #returntype
    for i in 256
    {
        result[i] = cast(u8, Math.clamp(((cast(f32, i) - 128.0) * level) + 128.0, 0.0, 255.0))
    }

    return result
}
