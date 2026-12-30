//! Role: Finds the ICC profile of a decoded image, and converts inks to sRGB.

#global #[Swag.StrictSafety]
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

// Converts a row of interleaved inks, of type `T`, to three channels, with red first when `Rgb` is set. A sample is the amount of its
// ink, or the light that the ink leaves when `isLight` is set. The target can be the source.
internal func convertInkRow!{T, Rgb: bool}(source: [..] const u8, target: [..] u8, pixels: u64, samples: u32, profile: *const Transform, isLight: bool)
{
    const FullScale = T == u16 ? 65535_u32 : 255_u32
    var last:  [4] u32
    var color: [3] T
    for x in pixels
    {
        let pixel         = Slice.loadAt!{#type [4] T}(source, x * samples * #sizeof(T))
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
        let ordered: [3] T = [color[First], color[1], color[2 - First]]
        Slice.storeAt(target, x * 3 * #sizeof(T), ordered)
    }
}

// Returns the record of the profile of a CMYK file whose pixels were decoded to RGB. The profile does not describe them.
internal func inkProfileRecord(profile: #move Array!{u8})->ImageMetadata
{
    var record: #returntype
    record.tag   = "ICC.CMYK"
    record.value = #move profile
    return record
}

internal func removeProfile(metadata: *Array!{ImageMetadata})
    where ends metadata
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
        where ends .metadata
        where waits
        where lends me
    {
        let encodedProfile = try profileBytes(.metadata.toSlice())
        let profile        = try Transform.parse(encodedProfile.toSlice())
        try convertImageToSrgb(me, ref profile)
        removeProfile(ref .metadata)
    }
}
