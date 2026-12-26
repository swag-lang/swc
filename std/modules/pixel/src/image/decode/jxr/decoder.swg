#global #[Swag.StrictSafety]

//! Format: JPEG XR and Windows Media Photo.
//! Supported: bilevel, grayscale, and RGB, including subsampled chroma and 8/16-bit integer and half/float sample storage.
//! Supported: spatial and frequency packets, tiles, all subbands, overlap filters, and separate or interleaved alpha planes.
//! Supported: CMYK to RGB conversion, fixed-point and packed RGB, and previews of independent components.
//! Not supported: arbitrary component counts or image sequences.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct Decoder {}

private func imageFormat(container: *const Container)->PixelFormat
{
    switch container.depth
    {
    case .Word, .Packed101010: return container.channels == 1 ? .Gray16 : container.hasAlpha ? .RGBA16 : .RGB16
    case .Half: return container.channels == 1 ? .GrayF16 : container.hasAlpha ? .RGBAF16 : .RGBF16
    case .Float, .SignedWord, .SignedDword, .Rgbe: return container.channels == 1 ? .GrayF32 : container.hasAlpha ? .RGBAF32 : .RGBF32
    default:    return container.channels == 1 ? .Gray8 : container.hasAlpha ? .RGBA8 : .RGB8
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"JPEG XR - Windows Media Photo", ".jxr;.wdp;.hdp"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let container = try readContainer(buffer)
        let stream    = try readStreamHeader(container.data)
        try validatePlane(ref stream, container.width, container.height, container.depth, container.channels, container.color, container.encodedChannels)
        let width  = outputWidth(ref container)
        let height = outputHeight(ref container)
        let format = imageFormat(ref container)
        if width > cast(u32, Swag.S32.Max) / (format.bitsPerPixel() / 8) or height > Swag.S32.Max
        {
            fail UnsupportedFormatError{"JPEG XR dimensions exceed image limits"}
        }

        try options.checkImage(cast(s32, width), cast(s32, height), format)

        let alpha = container.premultiplied and container.hasAlpha ? AlphaMode.Premultiplied : AlphaMode.Straight
        var image = options.decodePixels ? Image.create(cast(s32, width), cast(s32, height), format, alphaMode: alpha) : Image.describe(cast(s32, width), cast(s32, height), format, alpha)
        if format.isFloat()
        {
            // The fixed-point, half and float formats of the container use scRGB, whose light is linear.
            image.setColorEncoding(.Linear)
        }

        if options.decodePixels
        {
            try renderBytes(ref container, ref stream, image.pixels.toSlice(), true)
        }

        if options.decodeMetadata and container.icc.count
        {
            var profile: ImageMetadata
            profile.tag = container.color == .Ink ? "ICC.CMYK" : "ICC"
            profile.value.add(container.icc)
            image.metadata.add(#move profile)
        }

        if options.decodeMetadata and container.xmp.count
        {
            var record: ImageMetadata
            record.tag = "XMP"
            record.value.add(container.xmp)
            image.metadata.add(#move record)
        }

        return #move image
    }
}
