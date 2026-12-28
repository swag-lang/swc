#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Blends toward a color and reports the processor used. Alpha is unchanged.
    // Cpu and Auto use the eager implementation. Gpu accepts straight RGBA8 and BGRA8
    // and a finite factor in [0, 1]. It preserves the input if processing fails.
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
        try .checkStraightColorCompute()
        let tables = fadeColorTables(color, factor, .pixelFormat == .BGRA8)
        try .applyColorTableBytesGpu(device, Slice.asBytes(tables), 64)
    }
}

private func checkFadeFactor(factor: f32) fail
{
    if not Math.isFinite(factor) or factor < 0 or factor > 1
    {
        fail ImageProcessingError{"GPU image fade needs a finite factor in [0, 1]"}
    }
}
