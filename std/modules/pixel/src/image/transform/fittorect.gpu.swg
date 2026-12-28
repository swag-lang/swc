#global #[Swag.StrictSafety]

public impl Image
{
    // Fits the image inside a box and returns the processor used. See [[Pixel.Image.resize]]
    // for the supported GPU formats and modes. A failed operation leaves the image intact.
    mtd fitInside(width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement,
                  device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        let extent = try .checkedFitExtent(width, height, false)
        return try .resize(extent.width, extent.height, mode, placement, device)
    }

    // Returns a fitted copy and the processor used. See [[Pixel.Image.fitInside]].
    mtd const fittedInside(width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement,
                            device: maybe *Gpu.VulkanDevice = null)->{image: Image, placement: Swag.ComputePlacement} fail
        where waits
    {
        let extent = try .checkedFitExtent(width, height, false)
        return try .resized(extent.width, extent.height, mode, placement, device)
    }

    // Covers a box, center-crops and returns the processor used. Gpu accepts nearest sampling
    // on packed images and keeps the resized intermediate on the device until the crop finishes.
    // Cpu and Auto use the eager modes. Failed processing leaves the image intact.
    mtd cover(width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement,
              device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        let extent = try .checkedFitExtent(width, height, true)
        if placement != .Gpu
        {
            .cover(width, height, mode)
            return .Cpu
        }
        var image = try .coveredOnHardware(width, height, extent.width, extent.height, mode, device)
        .applyWorkingImage(ref image)
        return .Gpu
    }

    // Returns a covered copy and the processor used. See [[Pixel.Image.cover]].
    mtd const covered(width, height: s32, mode: ResizeMode, placement: Swag.ComputePlacement,
                       device: maybe *Gpu.VulkanDevice = null)->{image: Image, placement: Swag.ComputePlacement} fail
        where waits
    {
        let extent = try .checkedFitExtent(width, height, true)
        if placement != .Gpu
        {
            return {.covered(width, height, mode), .Cpu}
        }
        var image = try .coveredOnHardware(width, height, extent.width, extent.height, mode, device)
        return {#move image, .Gpu}
    }
}

impl Image
{
    private mtd const checkedFitExtent(width, height: s32, cover: bool)->{width, height: s32} fail
    {
        if not .isValid() or width <= 0 or height <= 0
        {
            fail ImageProcessingError{"Fitting an image needs valid pixels and positive box dimensions"}
        }
        let extent = fitImageExtent(.aspectRatio(), width, height, cover)
        if not (extent.scaled >= 1.0 and cast(f64, extent.scaled) <= cast(f64, Swag.S32.Max))
        {
            fail ImageProcessingError{"The fitted image exceeds the supported extent"}
        }
        let scaled = cast(s32, extent.scaled)
        return {extent.scaleWidth ? scaled : width, extent.scaleWidth ? height : scaled}
    }

    private mtd const coveredOnHardware(width, height, scaledWidth, scaledHeight: s32, mode: ResizeMode,
                                        device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        if mode != .Nearest
        {
            fail ImageProcessingError{"GPU image cover currently needs nearest sampling"}
        }
        var batch: ImageBatch
        batch.resize(scaledWidth, scaledHeight, .Nearest)
        batch.crop((scaledWidth - width) / 2, (scaledHeight - height) / 2, width, height)
        var result = try batch.run(me, .Gpu, device)
        return #move result.image
    }
}
