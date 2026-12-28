#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Applies gamma correction to the color channels.
    //
    // Each normalized channel is raised to `1 / level`, with `level` clamped to (0, 5]; values
    // above one brighten the image. Alpha is unchanged.
    mtd gamma(level: f32 = 2.2)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        let inverseGamma = inverseImageGamma(level)
        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            var context = inverseGamma
            .transformLogicalPixels(ref context)
            {
                let exponent = deref cast(*const f32, unwrap userData)
                value.r = Math.pow(Math.max(value.r, 0.0), exponent)
                value.g = Math.pow(Math.max(value.g, 0.0), exponent)
                value.b = Math.pow(Math.max(value.b, 0.0), exponent)
            }

            return
        }

        let channelLut = gammaColorTable(inverseGamma)
        .applyColorLuts(ref channelLut, ref channelLut, ref channelLut)
    }

    // Applies gamma correction with the requested compute placement and returns the placement used.
    //
    // Cpu and Auto use the eager [[Pixel.Image.gamma]] implementation. Gpu requires a compatible
    // hardware adapter. It supports straight packed integer images and premultiplied
    // RGBA8, BGRA8 and GrayAlpha8 within the compute extent limits.
    // The operation borrows `device` for the call if supplied. Failure leaves image bytes unchanged.
    mtd gamma(level: f32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .gamma(level)
            return .Cpu
        }

        if not .hasFastByteAdjustment() or .alphaMode == .Premultiplied
        {
            try .adjustPackedOnHardware(.Gamma, level, device)
            return .Gpu
        }

        let table = imageGammaColorTable(level)
        try .applyColorTableOnHardware(ref table, device)
        return .Gpu
    }
}

impl Image
{
    internal mtd gammaGpu(level: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if not .hasFastByteAdjustment() or .alphaMode == .Premultiplied
        {
            try .adjustPackedGpu(.Gamma, level, device)
            return
        }

        let inverseGamma = inverseImageGamma(level)
        let table = gammaColorTable(inverseGamma)
        try .applyColorTableGpu(device, ref table)
    }
}

internal func imageGammaColorTable(level: f32)->[256] u8 => gammaColorTable(inverseImageGamma(level))

private func inverseImageGamma(level: f32)->f32 => 1.0 / Math.clamp(level, Math.ConstF32.Epsilon, 5.0)

private func gammaColorTable(inverseGamma: f32)->[256] u8
{
    var result: #returntype
    for i in 256
    {
        result[i] = cast(u8, (Math.pow(i / 255.0, inverseGamma) * 255))
    }

    return result
}
