using Core, Core.Errors

// One lazy device for the selected compositing operations made by a read or replay.
internal struct FrameCompositionDevice
{
    borrowed: maybe Gpu.IDevice
    owned:    maybe *Gpu.VulkanDevice
}

impl FrameCompositionDevice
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
    mtd composeFrameOnGpu(frame: ImageFrameInfo, source: *const Image, composition: *FrameCompositionDevice) fail
        where ends .canvas.pixels
        where waits
    {
        let over = frame.blend == .Over
        let supported = source.pixelFormat == .RGBA8 or (not over and source.pixelFormat == .BGRA8)
        if not supported or .canvas.pixelFormat != .RGBA8 or
           .canvas.alphaMode != .Straight or source.alphaMode != .Straight
        {
            fail ImageProcessingError{"GPU animation composition needs straight RGBA8, or straight BGRA8 with Replace"}
        }

        try .canvas.checkPixelMapCompute()
        try source.checkPixelMapCompute()
        let bottom = .canvas.height - frame.y - frame.height
        let device = try composition.open()
        let mode = over ? Image.MixMode.SourceOver : .Copy
        var pixels = try .canvas.mixedByteGpu(source, frame.x, bottom, mode, device)
        swap(ref .canvas.pixels, ref pixels.pixels)
    }
}
