#global #[Swag.StrictSafety]
//! Format: Uncompressed HEIF with monochrome and embedded opacity components.
//
#global namespace Heif
#global internal

using Swag, Core, Core.Errors, Pixel

func decodeUncompressedGrayAlpha!{SampleBytes: u64}(input: [..] const u8, raster: *const Layout, tiling: *const UncompressedYuvTiles)->Image fail
{
    let layout      = ref raster.uncompressed
    var image       = Image.create(raster.width, raster.height, layout.pixelFormat())
    let stride      = cast(u64, image.rowStride)
    let height      = cast(u64, raster.height)
    let target      = image.pixels.toSlice()
    let component   = tiling.planar ? tiling.componentStride : SampleBytes
    let grayOffset  = layout.order[0] * component
    let alphaOffset = layout.order[1] * component
    let swap        = layout.littleEndian == Core.BIG_ENDIAN
    for tileY in cast(u64, layout.rows)
    {
        for tileX in cast(u64, layout.columns)
        {
            let tile    = input[(tileY * layout.columns + tileX) * tiling.bytes to]
            let xOffset = tileX * tiling.width * (4 * SampleBytes)
            for row in tiling.height
            {
                try checkDecodeCancellation()
                let pixels    = tile[row * tiling.lineStride to]
                let outputRow = height - 1 - (tileY * tiling.height + row)
                let output    = target[outputRow * stride + xOffset to]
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

private func expandGrayAlpha8(output: [..] u8, input: [..] const u8, width, grayOffset, alphaOffset: u64, planar: bool)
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
            gray  = Slice.loadAt!{U8x16}(input, x + grayOffset)
            alpha = Slice.loadAt!{U8x16}(input, x + alphaOffset)
        }
        else
        {
            let low   = Slice.loadAt!{U16x8}(input, 2 * x)
            let high  = Slice.loadAt!{U16x8}(input, 2 * x + 16)
            let a     = packUnsigned(cast #bit(S16x8, low & mask), cast #bit(S16x8, high & mask))
            let b     = packUnsigned(cast #bit(S16x8, low >> 8), cast #bit(S16x8, high >> 8))
            gray  = grayFirst ? a : b
            alpha = grayFirst ? b : a
        }

        let yy0    = cast #bit(U16x8, interleaveLow(gray, gray))
        let yy1    = cast #bit(U16x8, interleaveHigh(gray, gray))
        let ya0    = cast #bit(U16x8, interleaveLow(gray, alpha))
        let ya1    = cast #bit(U16x8, interleaveHigh(gray, alpha))
        let at = 4 * x
        Slice.storeAt(output, at, interleaveLow(yy0, ya0))
        Slice.storeAt(output, at + 16, interleaveHigh(yy0, ya0))
        Slice.storeAt(output, at + 32, interleaveLow(yy1, ya1))
        Slice.storeAt(output, at + 48, interleaveHigh(yy1, ya1))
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

private func expandGrayAlpha16(output: [..] u8, input: [..] const u8, width, grayOffset, alphaOffset: u64, planar, swap: bool)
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
            gray  = Slice.loadAt!{U16x8}(input, 2 * x + grayOffset)
            alpha = Slice.loadAt!{U16x8}(input, 2 * x + alphaOffset)
        }
        else
        {
            let low   = Slice.loadAt!{U32x4}(input, 4 * x)
            let high  = Slice.loadAt!{U32x4}(input, 4 * x + 16)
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
        let at = 8 * x
        Slice.storeAt(output, at, interleaveLow(yy0, ya0))
        Slice.storeAt(output, at + 16, interleaveHigh(yy0, ya0))
        Slice.storeAt(output, at + 32, interleaveLow(yy1, ya1))
        Slice.storeAt(output, at + 48, interleaveHigh(yy1, ya1))
        x += 8
    }

    while x < width
    {
        let gray  = Slice.loadAt!{u16}(input, x * step + grayOffset)
        let alpha = Slice.loadAt!{u16}(input, x * step + alphaOffset)
        let y     = swap ? Math.byteSwap(gray) : gray
        Slice.storeAt(output, 8 * x, y)
        Slice.storeAt(output, 8 * x + 2, y)
        Slice.storeAt(output, 8 * x + 4, y)
        Slice.storeAt(output, 8 * x + 6, swap ? Math.byteSwap(alpha) : alpha)
        x += 1
    }
}
