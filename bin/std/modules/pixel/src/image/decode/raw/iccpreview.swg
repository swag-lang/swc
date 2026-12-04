//! Role: Converts supported matrix and tone-curve profiles on rendered TIFF previews to sRGB.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct TiffPreviewProfile
{
    toSrgb:  Math.Matrix3x3
    gamma:   [3] f32
    enabled: bool
}

// ICC v2 and v4 profiles store tag offsets and fixed-point values in network order.
#[Swag.Inline]
private func profileWord(data: const [*] u8, offset: u64)->u32 => Tiff.rd32(data + offset, false)

private func profileGamma(tag: const [..] u8)->f32 fail
{
    if tag.count >= 12 and profileWord(tag.buffer, 0) == 0x63757276     // curv
    {
        let count = profileWord(tag.buffer, 8)
        if count == 0
        {
            return 1.0
        }

        if count == 1 and tag.count >= 14
        {
            return cast(f32, Tiff.rd16(tag.buffer + 12, false)) * (1.0 / 256)
        }
    }

    if tag.count >= 16 and profileWord(tag.buffer, 0) == 0x70617261 and not profileWord(tag.buffer, 8)     // para type 0
    {
        return cast(f32, cast #bit(s32, profileWord(tag.buffer, 12))) * (1.0 / 65536)
    }

    fail UnsupportedFormatError{"camera RAW preview needs simple ICC gamma curves"}
}

internal func readTiffPreviewProfile(bytes: const [..] u8)->TiffPreviewProfile fail
{
    if bytes.count < 132
    {
        fail InvalidFormatError{"camera RAW preview ICC header is truncated"}
    }

    let data     = bytes.buffer
    let size     = cast(u64, profileWord(data, 0))
    let version  = data[8]
    let count    = cast(u64, profileWord(data, 128))
    let tableEnd = 132 + count * 12
    if size > bytes.count or size < tableEnd or count > 64 or profileWord(data, 36) != 0x61637370     // acsp
    {
        fail InvalidFormatError{"camera RAW preview ICC tag table is invalid"}
    }

    if (version != 2 and version != 4) or
       profileWord(data, 16) != 0x52474220 or
       profileWord(data, 20) != 0x58595A20
    {
        fail UnsupportedFormatError{"camera RAW preview needs an RGB to XYZ ICC profile"}
    }

    var matrix: Math.Matrix3x3
    var gamma:  [3] f32
    var found:  u32
    for index in count
    {
        let indexAt = 132 + index * 12
        let code    = profileWord(data, indexAt)
        let offset  = cast(u64, profileWord(data, indexAt + 4))
        let length  = cast(u64, profileWord(data, indexAt + 8))
        if offset < tableEnd or offset > size or length > size - offset
        {
            fail InvalidFormatError{"camera RAW preview ICC tag exceeds its profile"}
        }

        var channel: u32
        switch code
        {
        case 0x7258595A, 0x72545243:
            channel = 0     // rXYZ, rTRC

        case 0x6758595A, 0x67545243:
            channel = 1     // gXYZ, gTRC

        case 0x6258595A, 0x62545243:
            channel = 2     // bXYZ, bTRC

        case 0x41324230, 0x41324231, 0x41324232:
            fail UnsupportedFormatError{"camera RAW preview ICC uses color lookup tables"}

        default:
            continue
        }

        let tag      = bytes[offset until offset + length]
        let colorant = (code & 255) == 0x5A
        let field    = (colorant ? 1_u32 : 8_u32) << channel
        if found & field
        {
            fail InvalidFormatError{"camera RAW preview repeats an ICC matrix or gamma tag"}
        }

        found |= field
        if colorant
        {
            if length < 20 or profileWord(tag.buffer, 0) != 0x58595A20
            {
                fail InvalidFormatError{"camera RAW preview ICC colorant is invalid"}
            }

            for k in 3_u32
            {
                let value = cast(f32, cast #bit(s32, profileWord(tag.buffer, 8 + k * 4))) * (1.0 / 65536)
                if Math.abs(value) > 2.0
                {
                    fail InvalidFormatError{"camera RAW preview ICC colorant exceeds its expected range"}
                }

                matrix.m[channel, k] = value
            }
        }
        else
        {
            let power = try profileGamma(tag)
            if power < 0.1 or power > 8.0
            {
                fail InvalidFormatError{"camera RAW preview ICC gamma exceeds its expected range"}
            }

            gamma[channel] = power
        }
    }

    if found != 63
    {
        fail UnsupportedFormatError{"camera RAW preview ICC needs three colorants and gamma curves"}
    }

    return {cameraXyzToSrgb(matrix, 1.0), gamma, true}
}

internal func convertTiffPreviewToSrgb(image: *Image, profile: const *TiffPreviewProfile)
{
    var curves: [3, 256] f32
    for channel in 3
    {
        for value in 256
        {
            curves[channel, value] = Math.pow(cast(f32, value) * (1.0 / 255), profile.gamma[channel])
        }
    }

    let source = image.pixels.storage()
    for i in image.pixels.count / 3
    {
        let pixel  = source + i * 3
        let linear = profile.toSrgb.transformVector({curves[0, pixel[0]], curves[1, pixel[1]], curves[2, pixel[2]]})
        pixel[0] = dngDisplayChannel(linear.x)
        pixel[1] = dngDisplayChannel(linear.y)
        pixel[2] = dngDisplayChannel(linear.z)
    }
}
