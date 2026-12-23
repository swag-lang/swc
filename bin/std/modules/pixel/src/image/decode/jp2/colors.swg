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

private func convertLabSamples!{T}(samples: [*] T, count: u64, channels: u32, lab: *const LabEncoding, precisions: [3] u32)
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
        let pixel = samples + index * channels
        let light = Icc.labToLinearSrgb(cast(f32, pixel[0]) * scales[0] - origins[0],
                                        cast(f32, pixel[1]) * scales[1] - origins[1],
                                        cast(f32, pixel[2]) * scales[2] - origins[2])
        #static if T == u16
        {
            pixel[0] = Icc.linearToSrgbWord(light.x)
            pixel[1] = Icc.linearToSrgbWord(light.y)
            pixel[2] = Icc.linearToSrgbWord(light.z)
        }
        else
        {
            pixel[0] = Icc.linearToSrgbByte(light.x)
            pixel[1] = Icc.linearToSrgbByte(light.y)
            pixel[2] = Icc.linearToSrgbByte(light.z)
        }
    }
}

private func convertLab(image: *Image, stream: *const Stream)
{
    let count      = cast(u64, image.width) * cast(u64, image.height)
    let channels   = cast(u32, image.pixelFormat.channels())
    let precisions = [stream.precisionOf(0), stream.precisionOf(1), stream.precisionOf(2)]
    let storage    = image.pixels.storage()
    if image.pixelFormat == .RGB16 or image.pixelFormat == .RGBA16
    {
        convertLabSamples!{u16}(cast([*] u16, storage), count, channels, ref stream.lab, precisions)
    }
    else
    {
        convertLabSamples!{u8}(storage, count, channels, ref stream.lab, precisions)
    }
}

private func convertCmyk(image: *Image)
{
    // Each pixel becomes smaller, so that the colors can replace the inks from the first one.
    let count   = cast(u64, image.width) * cast(u64, image.height)
    let format  = displayFormat(image.pixelFormat, .Cmyk)
    let storage = image.pixels.storage()
    if format == .RGB16
    {
        let words = cast([*] u16, storage)
        Tiff.convertCmykRow!{u16}(words, words, count, 4, Swag.U16.Max)
    }
    else
    {
        Tiff.convertCmykRow!{u8}(storage, storage, count, 4, Swag.U8.Max)
    }

    var result = Image.describe(image.width, image.height, format)
    result.pixels       = #move image.pixels
    result.pixels.count = result.byteCount
    result.metadata     = #move image.metadata
    deref image         = #move result
}

// Converts the samples of a decoded image from the colors that its container declares.
internal func convertColors(image: *Image, stream: *const Stream)
{
    switch stream.colors
    {
    case .Display: break
    case .Cmyk:    convertCmyk(image)
    case .Lab:     convertLab(image, stream)
    }
}
