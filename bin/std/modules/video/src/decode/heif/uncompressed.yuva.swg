#global #[Swag.Proven(.BoundCheck)]
//! Format: YCbCr 4:4:4 with an embedded opacity plane.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

func copyUncompressedYuvaAlpha(image: *Image, alpha: [*] const u8, alphaStride: u64) fail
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
        let pixels  = image.pixels.storage() + (height - 1 - row) * stride
        let samples = alpha + row * alphaStride
        var x: u64
        while x + 16 <= width
        {
            let source = Math.Simd.load(samples + x)
            for i in 4
            {
                let output = pixels + 4 * x + 16 * i
                let mask   = (Math.Simd.load(output) & Pixels) | Math.Simd.shuffle(source, Samples + cast(u8, 4 * i))
                Math.Simd.store(output, mask)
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

func splitPackedYuva444(luma, cb, cr, alpha: [*] u8, input: [*] const u8, width: u64, order: *const ([4] u8))
{
    let outputs = [luma, cb, cr, alpha]
    for channel in 4
    {
        let offset = (deref order)[channel]
        let output = outputs[channel]
        var x: u64
        while x + 4 <= width
        {
            const Selection = cast(Math.Simd.U8x16, [0_u8, 4, 8, 12, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128])
            let bytes = Math.Simd.shuffle(Math.Simd.load(input + x * 4), Selection + offset)
            cast([*] u32, output + x)[0] = cast #bit(Math.Simd.U32x4, bytes)[0]
            x += 4
        }

        while x < width
        {
            output[x] = input[4 * x + offset]
            x         += 1
        }
    }
}
