using Core, Core.Errors

// One lazy device for the selected rectangle copies made by a read or replay.
internal struct FrameReplacementDevice
{
    borrowed: maybe Gpu.IDevice
    owned:    maybe *Gpu.VulkanDevice
}

impl FrameReplacementDevice
{
    mtd open()->Gpu.IDevice fail
        where waits
    {
        if let device = .borrowed
        {
            return device
        }

        if not .owned
        {
            .owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        }

        return .owned
    }

    mtd close()
    {
        if let device = .owned
        {
            Gpu.VulkanDevice.close(device)
            .owned = null
        }
    }
}

impl ImageReader
{
    mtd replaceFrameOnGpu(frame: ImageFrameInfo, source: *const Image, replacement: *FrameReplacementDevice) fail
        where ends .canvas.pixels
        where waits
    {
        if .canvas.pixelFormat != .RGBA8 or .canvas.alphaMode != .Straight or source.alphaMode != .Straight or
           (source.pixelFormat != .RGBA8 and source.pixelFormat != .BGRA8)
        {
            fail ImageProcessingError{"GPU animation replacement needs straight RGBA8 or BGRA8 frames and an RGBA8 canvas"}
        }

        try .canvas.checkPixelMapCompute()
        try source.checkPixelMapCompute()
        let bottom = .canvas.height - frame.y - frame.height
        let device = try replacement.open()
        var pixels = try .canvas.mixedByteGpu(source, frame.x, bottom, .Copy, device)
        swap(ref .canvas.pixels, ref pixels.pixels)
    }
}
