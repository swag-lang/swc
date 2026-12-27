#global #[Swag.StrictSafety]

using Core

public impl Image
{
    // Inverts the color channels, leaving alpha unchanged.
    mtd invert()
        where lends me
    {
        if not .pixelFormat.isPacked()
        {
            return
        }

        if .pixelFormat.isGrayscale() or .pixelFormat.bitDepth() != 8 or .alphaMode == .Premultiplied
        {
            .transformLogicalPixels()
            {
                value.r = 1.0 - value.r
                value.g = 1.0 - value.g
                value.b = 1.0 - value.b
            }

            return
        }

        let keepAlpha = .pixelFormat.hasAlpha()
        if keepAlpha
        {
            .visitVectorBytes() #code(block, _)
            {
                let invertMask = cast(Math.Simd.U8x16, [255_u8, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0])
                Slice.storeAt(block, 0, Slice.loadAt!{Math.Simd.U8x16}(block, 0) ^ invertMask)
            }
        }
        else
        {
            .visitVectorBytes() #code(block, _)
            {
                Slice.storeAt(block, 0, Slice.loadAt!{Math.Simd.U8x16}(block, 0) ^ Math.Simd.splat(255_u8))
            }
        }

        let pixels = .pixels.toSlice()
        var offset = .byteCount & ~15_u64
        while offset < .byteCount
        {
            if not keepAlpha or offset & 3 != 3
            {
                pixels[offset] = 255 - pixels[offset]
            }

            offset += 1
        }
    }
}
