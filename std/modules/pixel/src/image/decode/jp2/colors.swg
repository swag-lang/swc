#global #[Swag.StrictSafety]
//! Format: JPEG 2000 enumerated CMYK and CIE L*a*b* color spaces.
//! Role: Converts reconstructed samples to the RGB pixels of the image.

#global namespace Jp2

using Core

// Format of the image once the components with the given format are converted.
internal func displayFormat(samples: PixelFormat, colors: SampleColors)->PixelFormat
{
    if colors != .Cmyk
    {
        return samples
    }

    return samples == .RGBA16 ? .RGB16 : .RGB8
}

private func convertLabSamples!{T}(samples: [..] u8, count: u64, channels: u32, lab: *const LabEncoding, precisions: [3] u32)
{
    const FullScale = cast(f32, (1_u32 << (#sizeof(T) * 8)) - 1)
    var scales, origins: [3] f32
    for channel in 3
    {
        scales[channel]  = lab.ranges[channel] / FullScale
        origins[channel] = lab.ranges[channel] * lab.offsets[channel] / cast(f32, (1_u32 << precisions[channel]) - 1)
    }

    for index in count
    {
        let at    = index * channels * #sizeof(T)
        let pixel = Slice.loadAt!{#type [3] T}(samples, at)
        let light = Icc.labToLinearSrgb(cast(f32, pixel[0]) * scales[0] - origins[0],
                                        cast(f32, pixel[1]) * scales[1] - origins[1],
                                        cast(f32, pixel[2]) * scales[2] - origins[2])
        #static if T == u16
        {
            Slice.storeAt(samples, at, [linearToSrgbWord(light.x), linearToSrgbWord(light.y), linearToSrgbWord(light.z)])
        }
        else
        {
            Slice.storeAt(samples, at, [linearToSrgbByte(light.x), linearToSrgbByte(light.y), linearToSrgbByte(light.z)])
        }
    }
}

private func convertLab(image: *Image, stream: *const Stream)
{
    let count      = cast(u64, image.width) * cast(u64, image.height)
    let channels   = cast(u32, image.pixelFormat.channels())
    let precisions = [stream.precisionOf(0), stream.precisionOf(1), stream.precisionOf(2)]
    let bytes      = image.pixels.toSlice()
    if image.pixelFormat == .RGB16 or image.pixelFormat == .RGBA16
    {
        convertLabSamples!{u16}(bytes, count, channels, ref stream.lab, precisions)
    }
    else
    {
        convertLabSamples!{u8}(bytes, count, channels, ref stream.lab, precisions)
    }
}

private func convertCmyk(image: *Image)
    where ends image
{
    // Each pixel becomes smaller, so that the colors can replace the inks from the first one.
    let count  = cast(u64, image.width) * cast(u64, image.height)
    let format = displayFormat(image.pixelFormat, .Cmyk)
    let bytes  = image.pixels.toSlice()
    if format == .RGB16
    {
        Tiff.convertCmykRow!{u16}(bytes, bytes, count, 4, Swag.U16.Max)
    }
    else
    {
        Tiff.convertCmykRow!{u8}(bytes, bytes, count, 4, Swag.U8.Max)
    }

    var result = Image.describe(image.width, image.height, format)
    result.metadata = #move image.metadata
    result.pixels   = #move image.pixels
    result.pixels.resize(result.byteCount)
    deref image         = #move result
}

// Converts the samples of a decoded image from the colors that its container declares.
internal func convertColors(image: *Image, stream: *const Stream)
    where ends image
{
    switch stream.colors
    {
    case .Display: break
    case .Cmyk:    convertCmyk(image)
    case .Lab:     convertLab(image, stream)
    }
}
