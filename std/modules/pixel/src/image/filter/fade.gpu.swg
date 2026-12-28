#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Blends toward a color and reports the processor used. Alpha is unchanged.
    // Cpu and Auto use the eager implementation. Gpu accepts straight packed integer
    // formats and premultiplied RGBA8, BGRA8 and GrayAlpha8, with a finite factor in [0, 1].
    // It preserves the input if processing fails.
    mtd fade(color: Color, factor: f32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .fade(color, factor)
            return .Cpu
        }
        try checkFadeFactor(factor)
        if not .hasFastByteAdjustment() or .alphaMode == .Premultiplied
        {
            try .fadePackedOnHardware(color, factor, device)
            return .Gpu
        }

        let tables = fadeColorTables(color, factor, .pixelFormat == .BGRA8)
        try .applyColorTableBytesOnHardware(Slice.asBytes(tables), 64, device)
        return .Gpu
    }
}

internal impl Image
{
    mtd fadeGpu(color: Color, factor: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try checkFadeFactor(factor)
        if not .hasFastByteAdjustment() or .alphaMode == .Premultiplied
        {
            try .fadePackedOnDevice(color, factor, device)
            return
        }

        try .checkStraightColorCompute()
        let tables = fadeColorTables(color, factor, .pixelFormat == .BGRA8)
        try .applyColorTableBytesGpu(device, Slice.asBytes(tables), 64)
    }
    private mtd fadePackedOnHardware(color: Color, factor: f32, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where waits
    {
        try .checkPackedAdjustmentGpu(true)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image fading needs a hardware compute device"}
            }
            try .fadePackedOnDevice(color, factor, borrowed)
            return
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .fadePackedOnDevice(color, factor, owned)
    }

    private mtd fadePackedOnDevice(color: Color, factor: f32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkPackedAdjustmentGpu(true)
        let associated = .alphaMode == .Premultiplied
        var ramp = associated ? associatedAdjustmentRamp(.pixelFormat) : packedAdjustmentRamp(.pixelFormat)
        ramp.fade(color, factor)
        let table = associated ? associatedAdjustmentTable(ref ramp, perChannel: true) :
                                 packedAdjustmentTable(ref ramp, perChannel: true)
        let result = try .mappedPackedCurveGpu(table.toSlice(), device, perChannel: true, byAlpha: associated)
        Slice.copy(.pixels.toSlice(), result.pixels.toSlice())
    }
}

private func checkFadeFactor(factor: f32) fail
{
    if not Math.isFinite(factor) or factor < 0 or factor > 1
    {
        fail ImageProcessingError{"GPU image fade needs a finite factor in [0, 1]"}
    }
}
