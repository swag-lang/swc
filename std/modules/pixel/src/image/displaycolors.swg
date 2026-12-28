#global #[Swag.StrictSafety]
//! Role: Converts decoded pictures to the sRGB colors that a display shows, from what their file says of its colors.

#global #[Swag.Safety(.NaN, false)]

using Swag, Core, Core.Errors

// Records of a picture that was converted. The original names would describe pixels that no longer exist.
private const ConvertedProfileTag = "ICC.Source"
private const ConvertedPointsTag  = "cICP.Source"
private const InkProfileTag       = "ICC.CMYK"
private const CodePointsTag       = "cICP"

impl DecodeOptions
{
    // Returns the options of a decoder whose result goes through [[Pixel.DecodeOptions.finishColors]].
    internal mtd const withoutDisplayColors()->DecodeOptions
    {
        var result: #returntype = deref me
        if .useDisplayColors
        {
            result.decodeMetadata      = true
            result.skipsDamagedProfile = true
            result.useDisplayColors    = false
        }

        return result
    }

    // Gives a decoded image the colors and the metadata that these options ask for.
    internal mtd const finishColors(image: *Image)
        where ends image
    {
        if not .useDisplayColors
        {
            return
        }

        if .decodePixels
        {
            image.convertToDisplayColors()
        }

        if not .decodeMetadata
        {
            image.metadata.clear()
        }
    }
}

// Returns the transform of the only description of the colors among the records, or fails without a usable one.
internal func displayTransform(metadata: [..] const ImageMetadata)->Icc.Transform fail
{
    for ref record in metadata where not record.signature and record.isTag(CodePointsTag) and record.value.count == 4
    {
        return try Icc.Transform.fromCodePoints(record.value[0], record.value[1])
    }

    let profile = try Icc.profileBytes(metadata)
    return try Icc.Transform.parse(profile.toSlice())
}

public impl Image
{
    // Converts the picture to sRGB in place when its file describes other colors, for a display.
    //
    // The description is an embedded ICC profile, or the `cICP` record of four code points of
    // Rec. ITU-T H.273 that some decoders attach. Nothing changes without a description, with one that is
    // damaged or not supported, with one of sRGB, or in a floating-point format. Pixel format, size
    // and alpha are kept. The consumed description stays in the metadata under a name that no encoder takes for
    // the profile of the pixels. Use [[Pixel.DecodeOptions.useDisplayColors]] to convert while decoding,
    // and [[Pixel.Image.convertIccToSrgb]] to learn why a profile cannot be used.
    mtd convertToDisplayColors()
        where ends .metadata
    {
        if not .isValid() or .pixelFormat.isFloat() or .metadata.isEmpty()
        {
            return
        }

        let transform = catch displayTransform(.metadata.toSlice())
        {
            return
        }
        if transform.isSrgb()
        {
            return
        }

        catch Icc.convertImageToSrgb(me, ref transform)
        {
            return
        }
        .rememberDisplayConversion()
    }

    // Applies the display color transform using the selected processor and reports the placement.
    // Gpu applies the exact native grayscale table, preserving the original pixels and profile
    // if validation or the device operation fails. File descriptions are parsed on the host.
    mtd convertToDisplayColors(placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where ends .metadata
        where ends .pixels
        where ends .workingBuffer
        where waits
    {
        if placement != .Gpu
        {
            .convertToDisplayColors()
            return .Cpu
        }
        if not .isValid() or .pixelFormat.isFloat() or .metadata.isEmpty()
        {
            return .Cpu
        }

        let transform = catch displayTransform(.metadata.toSlice())
        {
            return .Cpu
        }
        if transform.isSrgb()
        {
            return .Cpu
        }

        try .applyGrayProfileOnHardware(ref transform, device)
        .rememberDisplayConversion()
        return .Gpu
    }

    private mtd rememberDisplayConversion()
        where ends .metadata
    {
        for ref record in .metadata where record.isTag(CodePointsTag)
        {
            record.tag = ConvertedPointsTag
            return
        }

        let profile = catch Icc.profileBytes(.metadata.toSlice()) orelse {}
        Icc.removeProfile(ref .metadata)
        var record: ImageMetadata
        record.tag   = ConvertedProfileTag
        record.value = #move profile
        .metadata.add(#move record)
    }

    // Reports whether the pixels were converted from the colors of the file, by
    // [[Pixel.Image.convertToDisplayColors]] or by the decoder of a CMYK picture that has a profile.
    //
    // The answer comes from the metadata, so it is lost with it.
    mtd const hasDisplayColors()->bool
    {
        for ref record in .metadata where not record.signature
        {
            if record.isTag(ConvertedProfileTag) or
               record.isTag(ConvertedPointsTag) or
               record.isTag(InkProfileTag)
            {
                return true
            }
        }

        return false
    }
}
