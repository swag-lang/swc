#global #[Swag.StrictSafety]

public impl Image
{
    // Flips the image vertically using the requested placement and returns the processor used.
    // The operation preserves encoded samples and metadata. A GPU failure leaves the image intact.
    mtd flip(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .flip()
            return .Cpu
        }
        try .applyHardwarePermutation(4, device)
        return .Gpu
    }

    // Returns a vertically flipped copy and the processor used. See [[Pixel.Image.flip]].
    mtd const flipped(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.flipped(), .Cpu}
        }
        return {try .copyHardwarePermutation(4, device), .Gpu}
    }

    // Mirrors the image left to right and returns the processor used. See [[Pixel.Image.flip]] for placement.
    mtd mirror(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .mirror()
            return .Cpu
        }
        try .applyHardwarePermutation(2, device)
        return .Gpu
    }

    // Returns a left-to-right mirrored copy and the processor used. See [[Pixel.Image.mirror]].
    mtd const mirrored(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.mirrored(), .Cpu}
        }
        return {try .copyHardwarePermutation(2, device), .Gpu}
    }

    // Rotates the image by a predefined angle and returns the processor used. See [[Pixel.Image.flip]] for placement.
    mtd rotate(angle: Rotation, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .rotate(angle)
            return .Cpu
        }
        try .applyHardwarePermutation(try rotationOrientation(angle), device)
        return .Gpu
    }

    // Returns a rotated copy and the processor used. See [[Pixel.Image.rotate]].
    mtd const rotated(angle: Rotation, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.rotated(angle), .Cpu}
        }
        return {try .copyHardwarePermutation(try rotationOrientation(angle), device), .Gpu}
    }

    // Returns an upright copy for an EXIF Orientation and the processor used. See [[Pixel.Image.orient]].
    mtd const oriented(orientation: u32, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { image: Image, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.oriented(orientation), .Cpu}
        }
        var image = try .copyHardwarePermutation(orientation, device)
        if orientation >= 2 and orientation <= 8
        {
            Exif.resetOrientation(ref image.metadata)
        }
        return {#move image, .Gpu}
    }
}

impl Image
{
    private mtd applyHardwarePermutation(orientation: u32, device: maybe *Gpu.VulkanDevice) fail
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        var image = try .permutedOnHardware(orientation, device)
        .applyWorkingImage(ref image)
    }

    private mtd const copyHardwarePermutation(orientation: u32, device: maybe *Gpu.VulkanDevice)->Image fail
        where waits
    {
        var image = try .permutedOnHardware(orientation, device)
        image.metadata = .metadata
        return #move image
    }
}

private func rotationOrientation(angle: Image.Rotation)->u32 fail
{
    switch angle
    {
    case .Clockwise90: return 6
    case .HalfTurn:    return 3
    case .Clockwise270: return 8
    }
    fail ImageProcessingError{"Unknown image rotation angle"}
}
