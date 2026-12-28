#global #[Swag.StrictSafety]

using Core, Core.Errors

public impl Image
{
    // Converts an embedded ICC profile to sRGB with the selected processor.
    // Gpu applies the exact native grayscale transfer table to straight Gray8, GrayAlpha8,
    // Gray16 and GrayAlpha16. Profile parsing and table preparation remain on the host.
    // A strict GPU failure preserves the original pixels and metadata.
    mtd convertIccToSrgb(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .metadata
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            try .convertIccToSrgb()
            return .Cpu
        }

        let bytes   = try Icc.profileBytes(.metadata.toSlice())
        let profile = try Icc.Transform.parse(bytes.toSlice())
        try .applyGrayProfileOnHardware(ref profile, device)
        Icc.removeProfile(ref .metadata)
        return .Gpu
    }
}

internal impl Image
{
    mtd const checkGrayProfileGpu(profile: *const Icc.Transform) fail
    {
        try .checkPixelMapCompute()
        if profile.space != .Gray or
           not .pixelFormat.isGrayscale() or
           .pixelFormat.isFloat() or
           .alphaMode != .Straight
        {
            fail UnsupportedFormatError{"GPU ICC conversion requires a grayscale profile and straight packed integer gray pixels"}
        }
    }

    mtd applyGrayProfileOnHardware(profile: *const Icc.Transform, device: maybe *Gpu.VulkanDevice) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        try .checkGrayProfileGpu(profile)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"ICC conversion needs a hardware compute device"}
            }

            try .applyGrayProfileGpu(profile, borrowed)
            return
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .applyGrayProfileGpu(profile, owned)
    }

    mtd applyGrayProfileGpu(profile: *const Icc.Transform, device: Gpu.IDevice) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        try .checkGrayProfileGpu(profile)
        let bits   = .pixelFormat.bitDepth()
        let pixels = .byteCount / .bytesPerPixel
        var table  = bits == 8 ? Icc.grayComputeTable!{u8}(profile, pixels) : Icc.grayComputeTable!{u16}(profile, pixels)
        if .pixelFormat.hasAlpha()
        {
            for ref pair, code in table
            {
                deref pair |= cast(u32, code) << 16
            }
        }

        try .applyPackedCurveGpu(table.toSlice(), device)
    }
}
