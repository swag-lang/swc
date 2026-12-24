//! Role: Finds the ICC profile of a decoded image, and converts the image to sRGB.

#global namespace Icc

using Swag, Core, Core.Errors

// Returns the bytes of the only profile among the records, with the segments of a JPEG file joined.
internal func profileBytes(metadata: [..] const ImageMetadata)->Array!{u8} fail
{
    var direct: maybe [..] const u8
    var directCount = 0_u32
    var jpegCount   = 0_u32
    for record in metadata
    {
        if record.signature == 0 and record.isTag("ICC")
        {
            direct      = record.toSlice()
            directCount += 1
        }
        else if record.signature == 2 and record.isTag("ICC_PROFILE")
        {
            jpegCount += 1
        }
    }

    if directCount == 1 and not jpegCount and direct
    {
        if direct.count > MaxProfileBytes
        {
            fail UnsupportedFormatError{"ICC profile exceeds the 64 MiB limit"}
        }

        var result: #returntype
        result.add(direct)
        return result
    }

    if directCount or not jpegCount or jpegCount > 255
    {
        fail InvalidFormatError{"image must contain one complete ICC profile"}
    }

    var profileCount = 0_u32
    for record in metadata where record.signature == 2 and record.isTag("ICC_PROFILE")
    {
        if record.value.count < 2
        {
            fail InvalidFormatError{"JPEG ICC segment header is truncated"}
        }

        if not profileCount
        {
            profileCount = record.value[1]
        }

        if record.value[1] != profileCount
        {
            fail InvalidFormatError{"JPEG ICC segments disagree on the profile count"}
        }
    }

    if profileCount != jpegCount
    {
        fail InvalidFormatError{"JPEG ICC segment sequence is incomplete"}
    }

    var result: #returntype
    for sequence in 1 until profileCount + 1
    {
        var foundIndex = Swag.U64.Max
        for recordIndex in metadata.count
        {
            let record = ref metadata[recordIndex]
            if record.signature == 2 and record.isTag("ICC_PROFILE") and record.value[0] == sequence
            {
                if foundIndex != Swag.U64.Max
                {
                    fail InvalidFormatError{"JPEG ICC segment sequence contains a duplicate"}
                }

                foundIndex = recordIndex
            }
        }

        if foundIndex == Swag.U64.Max
        {
            fail InvalidFormatError{"JPEG ICC segment sequence is incomplete"}
        }

        let payload = metadata[foundIndex].toSlice()[2 to]
        if payload.count > MaxProfileBytes - result.count
        {
            fail UnsupportedFormatError{"ICC profile exceeds the 64 MiB limit"}
        }

        result.add(payload)
    }

    return result
}

// The curves of a profile at every value of a sample of eight bits.
private struct SampleCurves
{
    values: [3, 256] f32
}

internal func convertImageToSrgb(image: *Image, profile: *const Transform) fail
{
    const RowsPerBatch = 16
    if not image.isValid()
    {
        fail InvalidFormatError{"ICC conversion requires a decoded image"}
    }

    let format  = image.pixelFormat
    let isBytes = format == .RGB8 or
                  format == .BGR8 or
                  format == .RGBA8 or
                  format == .BGRA8 or
                  format == .Gray8 or
                  format == .GrayAlpha8
    let rgb = format == .RGB8 or
              format == .BGR8 or
              format == .RGBA8 or
              format == .BGRA8 or
              format == .RGB16 or
              format == .RGBA16
    let gray = format == .Gray8 or format == .Gray16 or format == .GrayAlpha8 or format == .GrayAlpha16
    if (profile.space == .Rgb and not rgb) or
       (profile.space == .Gray and not gray and not (rgb and hasEqualChannels(image))) or
       profile.space == .Cmyk
    {
        fail UnsupportedFormatError{"ICC profile color space does not match the pixel format"}
    }

    // Samples of eight bits need each curve value only once, unless alpha multiplies them.
    let hasAlpha  = format == .RGBA8 or format == .BGRA8 or format == .GrayAlpha8
    let usesTable = isBytes and not profile.hasStages and not (hasAlpha and image.alphaMode == .Premultiplied)
    var curves: SampleCurves
    if usesTable
    {
        for channel in profile.inputCount
        {
            for value in 256
            {
                curves.values[channel, value] = profile.inputs[channel].evaluate(cast(f32, value) * (1.0 / 255))
            }
        }
    }

    let shared  = ref curves
    let batches = (cast(u64, image.height) + RowsPerBatch - 1) / RowsPerBatch
    parallel for |image, profile, shared, usesTable| batch in batches
    {
        let first = batch * RowsPerBatch
        for row in first until Math.min(first + RowsPerBatch, cast(u64, image.height))
        {
            convertRow(image, row, profile, usesTable ? shared : null)
        }
    }
}

// Tells whether every color is a gray, as in a grayscale file that its decoder expanded to RGB.
private func hasEqualChannels(image: *const Image)->bool
{
    for row in cast(u64, image.height)
    {
        let rowStart = image.pixels.storage() + row * cast(u64, image.rowStride)
        for column in cast(u64, image.width)
        {
            let value = readLogicalPixelValue(rowStart + column * image.bytesPerPixel, image.pixelFormat, image.alphaMode)
            if value.r != value.g or value.g != value.b
            {
                return false
            }
        }
    }

    return true
}

private func convertRow(image: *Image, row: u64, profile: *const Transform, curves: maybe *const SampleCurves)
{
    let format         = image.pixelFormat
    let isGray         = profile.space == .Gray
    let rowStart       = image.pixels.storage() + row * cast(u64, image.rowStride)
    var last:  [4] f32 = [-1, -1, -1, -1]
    var color: Math.Vector3
    for column in cast(u64, image.width)
    {
        let pixel = rowStart + column * image.bytesPerPixel
        var value = readLogicalPixelValue(pixel, format, image.alphaMode)
        let source: [4] f32 = [value.r, value.g, value.b, 0]
        if source != last
        {
            last = source
            var light: Math.Vector3
            if curves and profile.space == .Rgb
            {
                light = profile.toSrgb.transformVector({curves.values[0, cast(u32, value.r * 255 + 0.5)],
                                                        curves.values[1, cast(u32, value.g * 255 + 0.5)],
                                                        curves.values[2, cast(u32, value.b * 255 + 0.5)]})
            }
            else
            {
                light = profile.toLinearSrgb(source)
            }

            color = {linearToSrgb(light.x), linearToSrgb(light.y), linearToSrgb(light.z)}
        }

        value.r = isGray ? color.y : color.x
        value.g = color.y
        value.b = isGray ? color.y : color.z
        writeLogicalPixelValue(pixel, format, image.alphaMode, value)
    }
}

// Converts a row of interleaved inks to three channels, with red first when `Rgb` is set. A sample is the amount of its
// ink, or the light that the ink leaves when `isLight` is set. The target can be the source.
internal func convertInkRow!{T, Rgb: bool}(source: [*] const T, target: [*] T, pixels: u64, samples: u32, profile: *const Transform, isLight: bool)
{
    const FullScale = T == u16 ? 65535_u32 : 255_u32
    var last:  [4] u32
    var color: [3] T
    for x in pixels
    {
        let pixel         = source + x * samples
        let inks: [4] u32 = [pixel[0], pixel[1], pixel[2], pixel[3]]
        if x == 0 or inks != last
        {
            last = inks
            var amounts: [4] f32
            for ref amount, index in amounts
            {
                deref amount = cast(f32, isLight ? FullScale - inks[index] : inks[index]) / cast(f32, FullScale)
            }

            let light = profile.toLinearSrgb(amounts)
            #static if T == u16
            {
                color = [linearToSrgbWord(light.x), linearToSrgbWord(light.y), linearToSrgbWord(light.z)]
            }
            else
            {
                color = [linearToSrgbByte(light.x), linearToSrgbByte(light.y), linearToSrgbByte(light.z)]
            }
        }

        const First = Rgb ? 0 : 2
        target[x * 3]     = color[First]
        target[x * 3 + 1] = color[1]
        target[x * 3 + 2] = color[2 - First]
    }
}

// Moves the profile of a CMYK file, whose pixels were decoded to RGB, out of the records that describe the pixels.
internal func keepInkProfile(metadata: *Array!{ImageMetadata}, profile: #move Array!{u8})
{
    removeProfile(metadata)
    var record: ImageMetadata
    record.tag   = "ICC.CMYK"
    record.value = #move profile
    metadata.add(#move record)
}

private func removeProfile(metadata: *Array!{ImageMetadata})
{
    var index = metadata.count
    while index
    {
        index -= 1
        let record = ref metadata[index]
        if (record.signature == 0 and record.isTag("ICC")) or
           (record.signature == 2 and record.isTag("ICC_PROFILE"))
        {
            metadata.removeAtOrdered(index)
        }
    }
}

public impl Image
{
    // Converts an image with one ICC profile to sRGB in place.
    //
    // Reads version 2 to 4 profiles of RGB and grayscale devices, with tone curves and a matrix or with
    // a lookup table, and applies their relative colorimetric transform. JPEG APP2 segments are
    // reassembled from their sequence headers. The conversion preserves pixel format, alpha, and non-ICC
    // metadata, then removes the consumed ICC record because the pixels are sRGB. Fails when no
    // single profile is present, the profile is malformed or unsupported, or its color space does
    // not match the image's integer RGB or grayscale format. A grayscale profile also fits an RGB image
    // that holds nothing but grays. The image and its metadata stay unchanged
    // then. The decoders of CMYK pictures apply the ink profile themselves and keep it as `ICC.CMYK`.
    mtd convertIccToSrgb() fail
    {
        let encodedProfile = try profileBytes(.metadata.toSlice())
        let profile        = try Transform.parse(encodedProfile.toSlice())
        try convertImageToSrgb(me, ref profile)
        removeProfile(ref .metadata)
    }
}
