#global #[Swag.StrictSafety]

using Core

impl Image
{
    // Crops the image in place and returns the compute placement used.
    //
    // The pixel bounds are clamped as in the eager [[Pixel.Image.crop]] call. Cpu and Auto use
    // native execution. Gpu requires a valid packed image and a hardware compute device.
    // The device is borrowed for this call if supplied. Failure leaves the original image intact.
    public mtd crop(x, y, w, h: s32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .crop(x, y, w, h)
            return .Cpu
        }

        var result = try .croppedOnHardware(x, y, w, h, device)
        .applyWorkingImage(ref result)
        return .Gpu
    }

    // Crops to a top-left pixel rectangle and returns the compute placement used.
    public mtd crop(rectangle: Math.Rectangle, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        return try .crop(cast(s32, rectangle.x), cast(s32, rectangle.y), cast(s32, rectangle.width), cast(s32, rectangle.height), placement, device)
    }

    // Returns a cropped copy and the compute placement used.
    //
    // Clamping, placement and device borrowing follow the fallible [[Pixel.Image.crop]] overload.
    // The copy retains the source image's metadata. The source remains unchanged.
    public mtd const cropped(x, y, w, h: s32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.cropped(x, y, w, h), .Cpu}
        }

        var image = try .croppedOnHardware(x, y, w, h, device)
        image.metadata = .metadata
        return {#move image, .Gpu}
    }

    // Returns a copy cropped to a top-left pixel rectangle and the compute placement used.
    public mtd const cropped(rectangle: Math.Rectangle, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        return try .cropped(cast(s32, rectangle.x), cast(s32, rectangle.y), cast(s32, rectangle.width), cast(s32, rectangle.height), placement, device)
    }

    private mtd const croppedOnHardware(x, y, w, h: s32, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        try .checkPixelMapCompute()
        let map = try .cropPixelMap(x, y, w, h)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image cropping needs a hardware compute device"}
            }
            return try .rearrangedGpu(map, borrowed)
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return try .rearrangedGpu(map, owned)
    }

    internal mtd const cropPixelMap(x, y, w, h: s32)->ImagePixelMap fail
    {
        let bounds = .cropBounds(x, y, w, h)
        if bounds.width <= 0 or bounds.height <= 0
        {
            fail ImageProcessingError{"Image cropping needs a positive clamped extent"}
        }

        let start = (.height - bounds.y - bounds.height) * .width + bounds.x
        return {width: bounds.width, height: bounds.height, origin: start, rowStep: .width}
    }
}
