//! Role: Converts supported matrix and tone-curve profiles on rendered TIFF previews to sRGB.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct TiffPreviewProfile
{
    toSrgb:  Math.Matrix3x3
    gamma:   [3] f32
    enabled: bool
}

internal func readTiffPreviewProfile(bytes: [..] const u8)->TiffPreviewProfile fail
{
    let profile = try Icc.readProfile(bytes)
    if profile.space != .Rgb
    {
        fail UnsupportedFormatError{"camera RAW preview needs an RGB ICC profile"}
    }

    return {profile.toSrgb, profile.gamma, true}
}

internal func convertTiffPreviewToSrgb(image: *Image, profile: *const TiffPreviewProfile)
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
