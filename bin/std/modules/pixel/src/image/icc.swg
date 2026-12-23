//! Format: Common RGB and grayscale ICC matrix and tone-curve profiles.
//! Supported: Version 2 and 4 RGB-to-XYZ and gray-to-XYZ profiles with simple power curves.
//! Not supported: Lookup-table profiles, sampled curves, other device spaces, or non-XYZ PCS.
//! Role: Parses the bounded profile subset used by explicit sRGB conversion.

#global namespace Icc

using Swag, Core, Core.Errors

internal const MaxProfileBytes = 64_u64 * 1024 * 1024

internal enum ProfileSpace: u8
{
    Gray
    Rgb
}

internal struct Profile
{
    space:  ProfileSpace
    toSrgb: Math.Matrix3x3
    gamma:  [3] f32
}

internal const XyzD50ToSrgb = Math.Matrix3x3{m: [
    [3.13385618, -0.97876835, 0.07194526],
    [-1.61686665, 1.91614144, -0.22899141],
    [-0.49061463, 0.03345396, 1.40524272]]}

#[Swag.Inline]
internal func readProfileWord(data: [*] const u8, offset: u64)->u32
{
    return cast(u32, data[offset]) << 24 |
           cast(u32, data[offset + 1]) << 16 |
           cast(u32, data[offset + 2]) << 8 |
           cast(u32, data[offset + 3])
}

private func readGamma(tag: [..] const u8)->f32 fail
{
    if tag.count >= 12 and readProfileWord(tag.buffer, 0) == 0x63757276     // curv
    {
        let count = readProfileWord(tag.buffer, 8)
        if count == 0
        {
            return 1.0
        }

        if count == 1 and tag.count >= 14
        {
            let gamma = cast(f32, cast(u32, tag[12]) << 8 | tag[13]) * (1.0 / 256)
            if gamma >= 0.1 and gamma <= 8.0
            {
                return gamma
            }
        }
    }

    if tag.count >= 16 and
       readProfileWord(tag.buffer, 0) == 0x70617261 and
       readProfileWord(tag.buffer, 8) == 0
    {
        let gamma = cast(f32, cast #bit(s32, readProfileWord(tag.buffer, 12))) * (1.0 / 65536)
        if gamma >= 0.1 and gamma <= 8.0
        {
            return gamma
        }
    }

    fail UnsupportedFormatError{"ICC profile uses a tone curve outside the supported power curves"}
}

// Parses bounded v2/v4 matrix and power-curve profiles with XYZ connection space.
internal func readProfile(bytes: [..] const u8)->Profile fail
{
    if bytes.count > MaxProfileBytes
    {
        fail UnsupportedFormatError{"ICC profile exceeds the 64 MiB limit"}
    }

    if bytes.count < 132
    {
        fail InvalidFormatError{"ICC profile header is truncated"}
    }

    let data     = bytes.buffer
    let size     = cast(u64, readProfileWord(data, 0))
    let version  = data[8]
    let count    = cast(u64, readProfileWord(data, 128))
    let tableEnd = 132 + count * 12
    if size > bytes.count or size < tableEnd or count > 64 or readProfileWord(data, 36) != 0x61637370
    {
        fail InvalidFormatError{"ICC profile tag table is invalid"}
    }

    if (version != 2 and version != 4) or readProfileWord(data, 20) != 0x58595A20
    {
        fail UnsupportedFormatError{"ICC profile needs version 2 or 4 with XYZ connection space"}
    }

    let isGray = readProfileWord(data, 16) == 0x47524159
    if not isGray and readProfileWord(data, 16) != 0x52474220
    {
        fail UnsupportedFormatError{"ICC profile device color space is not RGB or grayscale"}
    }

    var matrix: Math.Matrix3x3
    var gamma:  [3] f32
    var found:  u32
    for index in count
    {
        let indexAt = 132 + index * 12
        let code    = readProfileWord(data, indexAt)
        let offset  = cast(u64, readProfileWord(data, indexAt + 4))
        let length  = cast(u64, readProfileWord(data, indexAt + 8))
        if offset < tableEnd or offset > size
        {
            fail InvalidFormatError{"ICC profile tag exceeds the profile size"}
        }

        if length > size - offset
        {
            fail InvalidFormatError{"ICC profile tag exceeds the profile size"}
        }

        if isGray
        {
            if code == 0x6B545243     // kTRC
            {
                if found & 1
                {
                    fail InvalidFormatError{"ICC profile repeats its grayscale tone curve"}
                }

                found    |= 1
                gamma[0] = try readGamma(bytes[offset until offset + length])
            }
            else if code == 0x77747074     // wtpt
            {
                if found & 2
                {
                    fail InvalidFormatError{"ICC profile repeats its media white point"}
                }

                found |= 2
                let tag = bytes[offset until offset + length]
                if length < 20 or readProfileWord(tag.buffer, 0) != 0x58595A20
                {
                    fail InvalidFormatError{"ICC profile media white point is invalid"}
                }

                let x = cast(f32, cast #bit(s32, readProfileWord(tag.buffer, 8))) * (1.0 / 65536)
                let y = cast(f32, cast #bit(s32, readProfileWord(tag.buffer, 12))) * (1.0 / 65536)
                let z = cast(f32, cast #bit(s32, readProfileWord(tag.buffer, 16))) * (1.0 / 65536)
                if Math.abs(x - 0.96422) > 0.02 or
                   Math.abs(y - 1.0) > 0.02 or
                   Math.abs(z - 0.82521) > 0.02
                {
                    fail UnsupportedFormatError{"ICC grayscale profile uses a non-D50 media white point"}
                }
            }

            continue
        }

        var channel: u32
        switch code
        {
        case 0x7258595A, 0x72545243: channel = 0
        case 0x6758595A, 0x67545243: channel = 1
        case 0x6258595A, 0x62545243: channel = 2
        case 0x41324230, 0x41324231, 0x41324232: fail UnsupportedFormatError{"ICC profile uses a lookup-table color transform"}
        default: continue
        }

        let tag        = bytes[offset until offset + length]
        let isColorant = (code & 255) == 0x5A
        let field      = (isColorant ? 1_u32 : 8_u32) << channel
        if found & field
        {
            fail InvalidFormatError{"ICC profile repeats a matrix or tone-curve tag"}
        }

        found |= field
        if isColorant
        {
            if length < 20 or readProfileWord(tag.buffer, 0) != 0x58595A20
            {
                fail InvalidFormatError{"ICC profile colorant is invalid"}
            }

            for component in 3_u32
            {
                let value = cast(f32, cast #bit(s32, readProfileWord(tag.buffer, 8 + component * 4))) * (1.0 / 65536)
                if Math.abs(value) > 2.0
                {
                    fail InvalidFormatError{"ICC profile colorant is out of range"}
                }

                matrix.m[channel, component] = value
            }
        }
        else
        {
            gamma[channel] = try readGamma(tag)
        }
    }

    if isGray
    {
        if found != 3
        {
            fail UnsupportedFormatError{"ICC grayscale profile needs a media white point and power curve"}
        }

        return {ProfileSpace.Gray, {}, [gamma[0], gamma[0], gamma[0]]}
    }

    if found != 63
    {
        fail UnsupportedFormatError{"ICC RGB profile needs three colorants and power curves"}
    }

    if Math.abs(matrix.determinant()) < 0.00001
    {
        fail InvalidFormatError{"ICC profile colorant matrix is singular"}
    }

    return {ProfileSpace.Rgb, matrix.multiplied(XyzD50ToSrgb), gamma}
}

private func linearToSrgb(value: f32)->f32
{
    if value <= 0.0031308
    {
        return value * 12.92
    }

    return 1.055 * Math.pow(value, 1.0 / 2.4) - 0.055
}

private const SrgbSteps = 16384

// Linear light in [0, 1] to encoded sRGB bytes.
#[Swag.Compiler]
private func buildSrgbBytes()->[SrgbSteps + 1] u8
{
    var result: #returntype
    for ref value, index in result
    {
        let light = cast(f32, index) / cast(f32, SrgbSteps)
        deref value = cast(u8, Math.round(Math.saturate(linearToSrgb(light)) * 255.0))
    }

    return result
}

private const SrgbBytes = #run buildSrgbBytes()

// Encodes linear light as an sRGB byte. Values outside [0, 1] saturate.
#[Swag.Inline]
internal func linearToSrgbByte(light: f32)->u8 =>
    SrgbBytes[cast(u64, Math.saturate(light) * cast(f32, SrgbSteps) + 0.5)]

// Encodes linear light as an sRGB word. Values outside [0, 1] saturate.
internal func linearToSrgbWord(light: f32)->u16 =>
    cast(u16, Math.saturate(linearToSrgb(Math.saturate(light))) * 65535.0 + 0.5)

// Converts CIE L*a*b* over the D50 white point, which the ICC connection space uses, to linear sRGB.
#[Swag.Inline]
internal func labToLinearSrgb(lightness, a, b: f32)->Math.Vector3
{
    #[Swag.Inline]
    func fromLab(value: f32)->f32 => value > 6.0 / 29.0 ? value * value * value : (value - 4.0 / 29.0) * (108.0 / 841.0)

    let fy    = (lightness + 16.0) / 116.0
    let color = Math.Vector3{0.9642 * fromLab(fy + a / 500.0), fromLab(fy), 0.8249 * fromLab(fy - b / 200.0)}
    return XyzD50ToSrgb.transformVector(color)
}

private func profileBytes(metadata: [..] const ImageMetadata)->Array!{u8} fail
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

internal func convertImageToSrgb(image: *Image, profile: *const Profile) fail
{
    if not image.isValid()
    {
        fail InvalidFormatError{"ICC conversion requires a decoded image"}
    }

    let format = image.pixelFormat
    let rgb    = format == .RGB8 or
                 format == .BGR8 or
                 format == .RGBA8 or
                 format == .BGRA8 or
                 format == .RGB16 or
                 format == .RGBA16
    let gray = format == .Gray8 or format == .Gray16 or format == .GrayAlpha8 or format == .GrayAlpha16
    if (profile.space == .Rgb and not rgb) or (profile.space == .Gray and not gray)
    {
        fail UnsupportedFormatError{"ICC profile color space does not match the pixel format"}
    }

    for row in cast(u64, image.height)
    {
        let rowStart = image.pixels.storage() + row * cast(u64, image.rowStride)
        for column in cast(u64, image.width)
        {
            let pixel = rowStart + column * image.bytesPerPixel
            var value = readLogicalPixelValue(pixel, format, image.alphaMode)
            if profile.space == .Rgb
            {
                let linear = profile.toSrgb.transformVector({Math.pow(value.r, profile.gamma[0]),
                                                             Math.pow(value.g, profile.gamma[1]),
                                                             Math.pow(value.b, profile.gamma[2])})
                value.r = linearToSrgb(linear.x)
                value.g = linearToSrgb(linear.y)
                value.b = linearToSrgb(linear.z)
            }
            else
            {
                let srgb = linearToSrgb(Math.pow(value.r, profile.gamma[0]))
                value.r = srgb
                value.g = srgb
                value.b = srgb
            }

            writeLogicalPixelValue(pixel, format, image.alphaMode, value)
        }
    }
}

public impl Image
{
    // Converts an image with one supported ICC profile to sRGB in place.
    //
    // Supported profiles are version 2 or 4 RGB or grayscale profiles with XYZ connection space,
    // an RGB matrix and simple power tone curves, or a D50 gray profile with a simple power curve.
    // ICC lookup tables and sampled curves are unsupported. JPEG APP2 segments are reassembled
    // from their sequence headers. The conversion preserves pixel format, alpha, and non-ICC
    // metadata, then removes the consumed ICC record because the pixels are sRGB. Fails when no
    // single profile is present, the profile is malformed or unsupported, or its color space does
    // not match the image's integer RGB or grayscale format.
    mtd convertIccToSrgb() fail
    {
        let encodedProfile = try profileBytes(.metadata.toSlice())
        let profile        = try readProfile(encodedProfile.toSlice())
        try convertImageToSrgb(me, ref profile)

        var index = .metadata.count
        while index
        {
            index -= 1
            let record = ref .metadata[index]
            if (record.signature == 0 and record.isTag("ICC")) or
               (record.signature == 2 and record.isTag("ICC_PROFILE"))
            {
                .metadata.removeAtOrdered(index)
            }
        }
    }
}
