//! Role: Converts supported matrix and tone-curve profiles on rendered TIFF previews to sRGB.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

internal struct TiffPreviewProfile
{
    transform: Icc.Transform
    enabled:   bool
}

internal func readTiffPreviewProfile(bytes: [..] const u8)->TiffPreviewProfile fail
{
    var profile = try Icc.Transform.parse(bytes)
    if profile.space != .Rgb
    {
        fail UnsupportedFormatError{"camera RAW preview needs an RGB ICC profile"}
    }

    return {#move profile, true}
}

internal func convertTiffPreviewToSrgb(image: *Image, profile: *const TiffPreviewProfile)
{
    let transform = ref profile.transform
    let source    = image.pixels.toSlice()
    if transform.hasStages
    {
        for i in image.pixels.count / 3
        {
            let pixel  = source[i * 3 until i * 3 + 3]
            let linear = transform.toLinearSrgb([cast(f32, pixel[0]) / 255, cast(f32, pixel[1]) / 255, cast(f32, pixel[2]) / 255, 0])
            pixel[0] = dngDisplayChannel(linear.x)
            pixel[1] = dngDisplayChannel(linear.y)
            pixel[2] = dngDisplayChannel(linear.z)
        }

        return
    }

    var curves: [3, 256] f32
    for channel in 3
    {
        for value in 256
        {
            curves[channel, value] = transform.inputs[channel].evaluate(cast(f32, value) * (1.0 / 255))
        }
    }

    for i in image.pixels.count / 3
    {
        let pixel  = source[i * 3 until i * 3 + 3]
        let linear = transform.toSrgb.transformVector({curves[0, pixel[0]], curves[1, pixel[1]], curves[2, pixel[2]]})
        pixel[0] = dngDisplayChannel(linear.x)
        pixel[1] = dngDisplayChannel(linear.y)
        pixel[2] = dngDisplayChannel(linear.z)
    }
}
