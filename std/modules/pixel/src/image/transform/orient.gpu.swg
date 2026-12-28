#global #[Swag.StrictSafety]

public impl Image
{
    // Turns the image upright from an EXIF Orientation using the requested placement.
    //
    // Returns the placement used. Cpu and Auto use the eager [[Pixel.Image.orient]] implementation.
    // Gpu requires a valid packed image and a hardware compute device. It preserves the encoded
    // pixel samples exactly and updates their geometry and EXIF metadata as the eager call does.
    // A device supplied by the caller is borrowed for this call. Otherwise Gpu opens and closes one.
    // Failed GPU processing leaves the image pixels, geometry and metadata intact.
    mtd orient(orientation: u32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null, keepWorkingBuffer = true)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .orient(orientation, keepWorkingBuffer)
            return .Cpu
        }

        try .checkPixelMapCompute()

        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image orientation needs a hardware compute device"}
            }
            try .orientGpu(orientation, borrowed, keepWorkingBuffer)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .orientGpu(orientation, owned, keepWorkingBuffer)
        }
        return .Gpu
    }
}

impl Image
{
    internal mtd orientGpu(orientation: u32, device: Gpu.IDevice, keepWorkingBuffer = true) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
    {
        let right  = .width - 1
        let bottom = (.height - 1) * .width
        let transposed = orientation >= 5 and orientation <= 8
        var map = ImagePixelMap{width: transposed ? .height : .width,
                                height: transposed ? .width : .height,
                                rowStep: .width}
        // Map the output's leftmost bottom pixel and its two steps into the source storage.
        switch orientation
        {
        case 2:
            map.origin     = right
            map.columnStep = -1
        case 3:
            map.origin     = bottom + right
            map.columnStep = -1
            map.rowStep    = -.width
        case 4:
            map.origin  = bottom
            map.rowStep = -.width
        case 5:
            map.origin     = bottom + right
            map.columnStep = -.width
            map.rowStep    = -1
        case 6:
            map.origin     = right
            map.columnStep = .width
            map.rowStep    = -1
        case 7:
            map.columnStep = .width
            map.rowStep    = 1
        case 8:
            map.origin     = bottom
            map.columnStep = -.width
            map.rowStep    = 1
        }

        var result = try .rearrangedGpu(map, device)
        .applyWorkingImage(ref result)
        if orientation >= 2 and orientation <= 8
        {
            Exif.resetOrientation(ref .metadata)
        }
        if not keepWorkingBuffer
        {
            .freeWorkingBuffer()
        }
    }
}
