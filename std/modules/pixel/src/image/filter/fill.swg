#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Sets every pixel to `color`.
    mtd fill(color: Color)
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            // Every pixel has the same bytes: one is encoded, then copied.
            let layout = .layout()
            let size   = cast(u64, layout.bytesPerPixel)
            let row    = .pixels.toSlice()[until size * cast(u64, layout.width)]
            writeLogicalPixelValue(row, layout.pixelFormat, layout.alphaMode, .sampleValue(color))
            for column in 1 until cast(u64, layout.width)
            {
                Slice.copy(row[column * size until (column + 1) * size], row[until size])
            }

            .repeatFirstRow()
            return
        }

        // A uniform byte color fills the packed buffer directly.
        if color.r == color.g and
           color.g == color.b and
           (not .pixelFormat.hasAlpha() or color.a == color.r)
        {
            Slice.fill(.pixels.toSlice()[until .byteCount], color.r)
            return
        }

        #[Swag.Mixin]
        mtd fillFirstLine!{PF: PixelFormat}()
        {
            let bytes = .pixels.toSlice()
            for x in cast(u64, .width)
            {
                let pix = bytes[x * .bytesPerPixel to][until .bytesPerPixel]
                convertToRGBA8!{PF}(pix, color.r, color.g, color.b, color.a)
            }
        }

        switch .pixelFormat
        {
        case .BGR8:  .fillFirstLine!{BGR8}()
        case .BGRA8: .fillFirstLine!{BGRA8}()
        case .RGB8:  .fillFirstLine!{RGB8}()
        case .RGBA8: .fillFirstLine!{RGBA8}()
        default:     unreachable
        }

        .repeatFirstRow()
    }
}
