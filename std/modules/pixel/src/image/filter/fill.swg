using Core

public impl Image
{
    // Sets every pixel to `color`.
    mtd fill(color: Color)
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
            let first  = .pixels.storage()
            writeLogicalPixelValue(first, layout.pixelFormat, layout.alphaMode, .sampleValue(color))
            for column in 1 until cast(u64, layout.width)
            {
                Memory.copy(first + column * size, first, size)
            }

            .repeatFirstRow()
            return
        }

        // A uniform byte color fills the packed buffer directly.
        if color.r == color.g and
           color.g == color.b and
           (not .pixelFormat.hasAlpha() or color.a == color.r)
        {
            Memory.set(.pixels.storage(), color.r, .byteCount)
            return
        }

        #[Swag.Mixin]
        mtd fillFirstLine!{PF: PixelFormat}()
        {
            var pix = .pixels.buffer
            for .width
            {
                convertToRGBA8!{PF}(cast([*] u8, unwrap pix), color.r, color.g, color.b, color.a)
                pix += .bytesPerPixel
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
