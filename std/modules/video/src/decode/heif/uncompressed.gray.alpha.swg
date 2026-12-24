//! Format: Uncompressed HEIF with monochrome and embedded opacity components.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

func decodeUncompressedGrayAlpha!{SampleBytes: u64}(input: [..] const u8, raster: *const Layout, tiling: *const UncompressedYuvTiles)->Image fail
{
    let layout      = ref raster.uncompressed
    var image       = Image.create(raster.width, raster.height, layout.pixelFormat())
    let source      = input.buffer
    let stride      = cast(u64, image.rowStride)
    let height      = cast(u64, raster.height)
    let target      = image.pixels.storage()
    let component   = tiling.planar ? tiling.componentStride : SampleBytes
    let grayOffset  = layout.order[0] * component
    let alphaOffset = layout.order[1] * component
    let swap        = layout.littleEndian == Core.BIG_ENDIAN
    for tileY in cast(u64, layout.rows)
    {
        for tileX in cast(u64, layout.columns)
        {
            let tile    = source + (tileY * layout.columns + tileX) * tiling.bytes
            let xOffset = tileX * tiling.width * (4 * SampleBytes)
            for row in tiling.height
            {
                try checkDecodeCancellation()
                let pixels    = tile + row * tiling.lineStride
                let outputRow = height - 1 - (tileY * tiling.height + row)
                let output    = target + outputRow * stride + xOffset
                #static if SampleBytes == 1
                {
                    expandGrayAlpha8(output, pixels, tiling.width, grayOffset, alphaOffset, tiling.planar)
                }
                else
                {
                    expandGrayAlpha16(output, pixels, tiling.width, grayOffset, alphaOffset, tiling.planar, swap)
                }
            }
        }
    }

    return #move image
}

private func expandGrayAlpha8(output: [*] u8, input: [*] const u8, width, grayOffset, alphaOffset: u64, planar: bool)
{
    using Math.Simd
    let grayFirst = (grayOffset == 0) != Core.BIG_ENDIAN
    let step      = planar ? 1_u64 : 2_u64
    let mask      = splat(255_u16)
    var x: u64
    while x + 16 <= width
    {
        var gray, alpha: U8x16
        if planar
        {
            gray  = load(input + x + grayOffset)
            alpha = load(input + x + alphaOffset)
        }
        else
        {
            let pairs = cast([*] const u16, input + 2 * x)
            let low   = load(pairs)
            let high  = load(pairs + 8)
            let a     = packUnsigned(cast #bit(S16x8, low & mask), cast #bit(S16x8, high & mask))
            let b     = packUnsigned(cast #bit(S16x8, low >> 8), cast #bit(S16x8, high >> 8))
            gray  = grayFirst ? a : b
            alpha = grayFirst ? b : a
        }

        let yy0    = cast #bit(U16x8, interleaveLow(gray, gray))
        let yy1    = cast #bit(U16x8, interleaveHigh(gray, gray))
        let ya0    = cast #bit(U16x8, interleaveLow(gray, alpha))
        let ya1    = cast #bit(U16x8, interleaveHigh(gray, alpha))
        let target = cast([*] u16, output + 4 * x)
        store(target, interleaveLow(yy0, ya0))
        store(target + 8, interleaveHigh(yy0, ya0))
        store(target + 16, interleaveLow(yy1, ya1))
        store(target + 24, interleaveHigh(yy1, ya1))
        x += 16
    }

    while x < width
    {
        let y = input[x * step + grayOffset]
        output[4 * x]     = y
        output[4 * x + 1] = y
        output[4 * x + 2] = y
        output[4 * x + 3] = input[x * step + alphaOffset]
        x += 1
    }
}

private func expandGrayAlpha16(output: [*] u8, input: [*] const u8, width, grayOffset, alphaOffset: u64, planar, swap: bool)
{
    using Math.Simd
    let grayFirst = (grayOffset == 0) != Core.BIG_ENDIAN
    let step      = planar ? 2_u64 : 4_u64
    let mask      = splat(65535_u32)
    var x: u64
    while x + 8 <= width
    {
        var gray, alpha: U16x8
        if planar
        {
            gray  = load(cast([*] const u16, input + 2 * x + grayOffset))
            alpha = load(cast([*] const u16, input + 2 * x + alphaOffset))
        }
        else
        {
            let pairs = cast([*] const u32, input + 4 * x)
            let low   = load(pairs)
            let high  = load(pairs + 4)
            let a     = packUnsigned(cast #bit(S32x4, low & mask), cast #bit(S32x4, high & mask))
            let b     = packUnsigned(cast #bit(S32x4, low >> 16), cast #bit(S32x4, high >> 16))
            gray  = grayFirst ? a : b
            alpha = grayFirst ? b : a
        }

        if swap
        {
            gray  = Math.byteSwap(gray)
            alpha = Math.byteSwap(alpha)
        }

        let yy0    = cast #bit(U32x4, interleaveLow(gray, gray))
        let yy1    = cast #bit(U32x4, interleaveHigh(gray, gray))
        let ya0    = cast #bit(U32x4, interleaveLow(gray, alpha))
        let ya1    = cast #bit(U32x4, interleaveHigh(gray, alpha))
        let target = cast([*] u32, output + 8 * x)
        store(target, interleaveLow(yy0, ya0))
        store(target + 4, interleaveHigh(yy0, ya0))
        store(target + 8, interleaveLow(yy1, ya1))
        store(target + 12, interleaveHigh(yy1, ya1))
        x += 8
    }

    let target = cast([*] u16, output)
    while x < width
    {
        let sample = input + x * step
        let gray   = cast([*] const u16, sample + grayOffset)[0]
        let alpha  = cast([*] const u16, sample + alphaOffset)[0]
        let y      = swap ? Math.byteSwap(gray) : gray
        target[4 * x]     = y
        target[4 * x + 1] = y
        target[4 * x + 2] = y
        target[4 * x + 3] = swap ? Math.byteSwap(alpha) : alpha
        x += 1
    }
}
