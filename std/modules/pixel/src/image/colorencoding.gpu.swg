#global #[Swag.StrictSafety]

using Core, Core.Errors

public impl Image
{
    // Converts color samples in place, returning the processor used. Gpu applies
    // the native transfer table to straight GrayF16, GrayAlphaF16, RGBF16 and
    // RGBAF16 pixels. Auto and changes to the encoding label alone stay on CPU.
    // A strict GPU failure leaves pixels, encoding and metadata unchanged.
    mtd convertColorEncoding(encoding: ColorEncoding, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if not .isValid() or encoding == .Unspecified
        {
            fail ImageProcessingError{"Color conversion requires a valid image and a known target encoding"}
        }

        if encoding == .Linear and not .pixelFormat.isFloat()
        {
            fail UnsupportedFormatError{"Linear light requires a floating-point pixel format"}
        }

        let changesSamples = (.colorEncoding == .Linear) != (encoding == .Linear)
        if placement != .Gpu or not changesSamples
        {
            .convertColorEncoding(encoding)
            return .Cpu
        }

        try .checkHalfEncodingGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Color conversion needs a hardware compute device"}
            }

            try .convertColorEncodingGpu(encoding, borrowed)
            return .Gpu
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        try .convertColorEncodingGpu(encoding, owned)
        return .Gpu
    }
}

internal impl Image
{
    mtd const checkHalfEncodingGpu() fail
    {
        try .checkPixelMapCompute()
        if not .pixelFormat.isFloat() or .pixelFormat.bitDepth() != 16 or .alphaMode != .Straight
        {
            fail UnsupportedFormatError{"GPU color conversion requires straight binary16 pixels"}
        }
    }

    mtd convertColorEncodingGpu(encoding: ColorEncoding, device: Gpu.IDevice) fail
        where lends me
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        try .checkHalfEncodingGpu()
        let table = halfEncodingCurve(encoding, .pixelFormat.isGrayscale())
        try .applyPackedCurveGpu(table.toSlice(), device)
        .colorEncoding = encoding
    }
}
