//! Format: Windows Metafile (WMF) and Enhanced Metafile (EMF, EMF+).
//! Supported: The whole picture at the size that the file states, over a transparent ground.
//! Not supported: What [[Pixel.Metafile.Omission]] names.
//! Role: Rasterizes the drawing that [[Pixel.Metafile.convert]] returns for the image codecs.
//
#global namespace Metafile

using Core, Core.Errors, Core.StrConv

internal struct Decoder {}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"WMF and EMF - Windows Metafile", ".wmf;.emf"}

    mtd impl decode(buf: [..] const u8, opt: DecodeOptions)->Image fail
        where ends any LinePath.polygon.points
    {
        const Longest = 32_768.0_f32

        let size = try naturalSize(buf)
        if size.x > Longest or size.y > Longest
        {
            fail UnsupportedFormatError{"metafile exceeds the raster size limit"}
        }

        let width  = Math.max(cast(s32, Math.round(size.x)), 1)
        let height = Math.max(cast(s32, Math.round(size.y)), 1)
        try opt.checkImage(width, height, .BGRA8)
        if not opt.decodePixels
        {
            return Image.describe(width, height, .BGRA8)
        }

        let conversion = try convert(buf)
        let drawing    = try Svg.Drawing.parse(conversion.svg.toString())
        var image      = drawing.rasterize(width, height)
        if not image.isValid()
        {
            fail UnsupportedFormatError{"metafile cannot be rasterized"}
        }

        return image
    }
}
