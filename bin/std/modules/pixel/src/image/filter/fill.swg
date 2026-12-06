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
            var logical = PixelValue{cast(f32, color.r) / 255.0, cast(f32, color.g) / 255.0,
                                     cast(f32, color.b) / 255.0, cast(f32, color.a) / 255.0}
            .transformLogicalPixels(ref logical)
            {
                deref value = deref cast(*const PixelValue, unwrap userData)
            }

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

        .visitPixels(stride: .width)
        {
            Memory.copy(pix, cast([*] u8, image.pixels.storage()), cast(u64, image.width) * image.bytesPerPixel)
        }
    }
}
