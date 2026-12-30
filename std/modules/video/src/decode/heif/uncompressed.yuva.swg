#global #[Swag.StrictSafety]
//! Format: YCbCr 4:4:4 with an embedded opacity plane.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

func copyUncompressedYuvaAlpha(image: *Image, alpha: [..] const u8, alphaStride: u64) fail
    where ends image.pixels
    where ends image.workingBuffer
{
    image.convertTo(.RGBA8)
    const Pixels  = cast(Math.Simd.U8x16, [255_u8, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255, 0])
    const Samples = cast(Math.Simd.U8x16, [128_u8, 128, 128, 0, 128, 128, 128, 1, 128, 128, 128, 2, 128, 128, 128, 3])
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let stride = cast(u64, image.rowStride)
    for row in height
    {
        try checkDecodeCancellation()
        let pixels  = image.pixels.toSlice()[(height - 1 - row) * stride to]
        let samples = alpha[row * alphaStride to]
        var x: u64
        while x + 16 <= width
        {
            let source = Slice.loadAt!{Math.Simd.U8x16}(samples, x)
            for i in 4_u32
            {
                let at   = 4 * x + 16 * i
                let mask = (Slice.loadAt!{Math.Simd.U8x16}(pixels, at) & Pixels) | Math.Simd.shuffle(source, Samples + cast(u8, 4 * i))
                Slice.storeAt(pixels, at, mask)
            }

            x += 16
        }

        while x < width
        {
            pixels[4 * x + 3] = samples[x]
            x += 1
        }
    }
}

func splitPackedYuva444(luma, cb, cr, alpha: [..] u8, input: [..] const u8, width: u64, order: *const ([4] u8))
{
    splitPackedYuvaChannel(luma, input, width, (deref order)[0])
    splitPackedYuvaChannel(cb, input, width, (deref order)[1])
    splitPackedYuvaChannel(cr, input, width, (deref order)[2])
    splitPackedYuvaChannel(alpha, input, width, (deref order)[3])
}

#[Swag.Inline]
private func splitPackedYuvaChannel(output: [..] u8, input: [..] const u8, width: u64, offset: u8)
{
    var x: u64
    while x + 4 <= width
    {
        const Selection = cast(Math.Simd.U8x16, [0_u8, 4, 8, 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
        let bytes = Math.Simd.shuffle(Slice.loadAt!{Math.Simd.U8x16}(input, x * 4), Selection + offset)
        Slice.storeAt(output, x, cast #bit(Math.Simd.U32x4, bytes)[0])
        x += 4
    }

    while x < width
    {
        output[x] = input[4 * x + offset]
        x         += 1
    }
}
