#global #[Swag.StrictSafety]

using Core

const HalfRgbLeft  = cast(Math.Simd.U8x16, [0_u8, 1, 2, 6, 7, 8, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
const HalfRgbRight = cast(Math.Simd.U8x16, [3_u8, 4, 5, 9, 10, 11, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])

// Each vector step reads 16 bytes of the 12 that it needs, and leaves the final one or two output pixels to the scalar tail.
#[Swag.NoInline]
private func halfByteRow3(top, bottom: [..] const u8, destination: [..] u8, width: u64)
{
    var x: u64
    while width - x >= 3
    {
        let a      = Slice.loadAt!{Math.Simd.U8x16}(top, x * 6)
        let b      = Slice.loadAt!{Math.Simd.U8x16}(bottom, x * 6)
        let a0     = Math.Simd.widenLow(Math.Simd.shuffle(a, HalfRgbLeft))
        let a1     = Math.Simd.widenLow(Math.Simd.shuffle(a, HalfRgbRight))
        let b0     = Math.Simd.widenLow(Math.Simd.shuffle(b, HalfRgbLeft))
        let b1     = Math.Simd.widenLow(Math.Simd.shuffle(b, HalfRgbRight))
        let sums   = (a0 + a1 + b0 + b1) >> 2
        let packed = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, sums), Math.Simd.splat(0_s16))
        let target = destination[x * 3 to][until 6]
        Slice.storeAt(target, 0, cast #bit(Math.Simd.U32x4, packed)[0])
        Slice.storeAt(target, 4, cast #bit(Math.Simd.U16x8, packed)[2])
        x += 2
    }

    for column in x until width
    {
        let above = top[column * 6 to][until 6]
        let below = bottom[column * 6 to][until 6]
        for channel in 3_u64
        {
            destination[column * 3 + channel] = cast(u8, ((above[channel] + #prom above[channel + 3] + #prom below[channel] + #prom below[channel + 3]) >> 2))
        }
    }
}

// Two four-channel output pixels use four source pixels from each row.
// Sum in 16-bit lanes before shifting, so rounding matches the scalar box filter.
#[Swag.NoInline]
private func halfByteRow4(top, bottom: [..] const u8, destination: [..] u8, width: u64)
{
    var x: u64
    while width - x >= 2
    {
        let a    = Slice.loadAt!{Math.Simd.U8x16}(top, x * 8)
        let b    = Slice.loadAt!{Math.Simd.U8x16}(bottom, x * 8)
        var low  = Math.Simd.widenLow(a) + Math.Simd.widenLow(b)
        var high = Math.Simd.widenHigh(a) + Math.Simd.widenHigh(b)
        low  += cast #bit(Math.Simd.U16x8, Math.Simd.align(cast #bit(Math.Simd.U8x16, low), cast #bit(Math.Simd.U8x16, low), 8))
        high += cast #bit(Math.Simd.U16x8, Math.Simd.align(cast #bit(Math.Simd.U8x16, high), cast #bit(Math.Simd.U8x16, high), 8))
        let packed = Math.Simd.packUnsigned(cast #bit(Math.Simd.S16x8, (low >> 2)), cast #bit(Math.Simd.S16x8, (high >> 2)))
        let other  = Math.Simd.align(packed, packed, 8)
        let result = Math.Simd.interleaveLow(cast #bit(Math.Simd.U32x4, packed), cast #bit(Math.Simd.U32x4, other))
        Slice.storeAt(destination, x * 4, cast #bit(Math.Simd.U64x2, result)[0])
        x += 2
    }

    if x < width
    {
        let above = top[x * 8 to][until 8]
        let below = bottom[x * 8 to][until 8]
        for channel in 4_u64
        {
            destination[x * 4 + channel] = cast(u8, ((above[channel] + #prom above[channel + 4] + #prom below[channel] + #prom below[channel + 4]) >> 2))
        }
    }
}

impl Image
{
    mtd const doHalfSize(dstImage: *Image)
        where lends dstImage
    {
        if .pixelFormat.hasAlpha() and .alphaMode == .Straight
        {
            // Keep premultiplied color in float until the box average is complete.
            var premultipliedSource = .convertedTo(.RGBAF32)
            premultipliedSource.convertAlphaTo(.Premultiplied)
            var filtered = premultipliedSource.createSimilar(dstImage.width, dstImage.height)
            premultipliedSource.doHalfSize(ref filtered)
            filtered.convertAlphaTo(.Straight)
            filtered.writeConvertedPixels(dstImage)

            return
        }

        if .pixelFormat == .RGBAF32 and dstImage.pixelFormat == .RGBAF32
        {
            let src: *const Image = me
            let dst  = dstImage.geometry()
            let rows = dstImage.storedRows()
            parallel for |src, const dst, rows| row in rows.count()
            {
                let stride     = cast(u64, src.rowStride)
                let sourceRow0 = src.pixels.toSlice()[row * 2 * stride to][until stride]
                let sourceRow1 = src.pixels.toSlice()[(row * 2 + 1) * stride to][until stride]
                let targetRow  = rows[row]
                for x in dst.width
                {
                    let above = sourceRow0[cast(u64, x) * 32 to][until 32]
                    let below = sourceRow1[cast(u64, x) * 32 to][until 32]
                    let sum   = Slice.loadAt!{Math.Simd.F32x4}(above, 0) + Slice.loadAt!{Math.Simd.F32x4}(above, 16) + Slice.loadAt!{Math.Simd.F32x4}(below, 0) + Slice.loadAt!{Math.Simd.F32x4}(below, 16)
                    Slice.storeAt(targetRow, cast(u64, x) * 16, sum * Math.Simd.splat(0.25_f32))
                }
            }

            return
        }

        let legacy = .pixelFormat == .BGR8 or
                     .pixelFormat == .BGRA8 or
                     .pixelFormat == .RGB8 or
                     .pixelFormat == .RGBA8
        if not legacy
        {
            let src: *const Image = me
            let dst  = dstImage.geometry()
            let rows = dstImage.storedRows()
            parallel for |src, const dst, rows| row in rows.count()
            {
                let stride     = cast(u64, src.rowStride)
                let sourceRow0 = src.pixels.toSlice()[row * 2 * stride to][until stride]
                let sourceRow1 = src.pixels.toSlice()[(row * 2 + 1) * stride to][until stride]
                let targetRow  = rows[row]
                for x in dst.width
                {
                    let size    = cast(u64, src.bytesPerPixel)
                    let above   = sourceRow0[cast(u64, x) * 2 * size to][until 2 * size]
                    let below   = sourceRow1[cast(u64, x) * 2 * size to][until 2 * size]
                    let p0      = readPixelValue(above, src.pixelFormat)
                    let p1      = readPixelValue(above[size to], src.pixelFormat)
                    let p2      = readPixelValue(below, src.pixelFormat)
                    let p3      = readPixelValue(below[size to], src.pixelFormat)
                    let average = PixelValue{
                        (p0.r + p1.r + p2.r + p3.r) * 0.25,
                        (p0.g + p1.g + p2.g + p3.g) * 0.25,
                        (p0.b + p1.b + p2.b + p3.b) * 0.25,
                        (p0.a + p1.a + p2.a + p3.a) * 0.25}
                    writePixelValue(targetRow[cast(u64, x) * dst.bytesPerPixel to], dst.pixelFormat, average)
                }
            }

            return
        }

        let src: *const Image = me
        let width = cast(u64, dstImage.width)
        let rows  = dstImage.storedRows()
        parallel for |src, width, rows| row in rows.count()
        {
            let bytes  = cast(u64, src.bytesPerPixel)
            let stride = cast(u64, src.rowStride)
            let row0   = src.pixels.toSlice()[2 * row * stride to][until stride]
            let row1   = src.pixels.toSlice()[(2 * row + 1) * stride to][until stride]
            let target = rows[row]
            if bytes == 4
            {
                halfByteRow4(row0, row1, target, width)
            }
            else
            {
                halfByteRow3(row0, row1, target, width)
            }
        }
    }

    // Halves both image dimensions with a 2x2 box filter.
    public mtd halve()
        where ends .pixels
        where ends .workingBuffer
    {
        Swag.assert(.width > 1 and .height > 1)
        var result = .takeWorkingImage(.width / 2, .height / 2, .pixelFormat)
        .doHalfSize(ref result)
        .applyWorkingImage(ref result)
    }

    // Returns a copy with both dimensions halved by a 2x2 box filter.
    public mtd const halved()->Image
    {
        Swag.assert(.width > 1 and .height > 1)
        var result: #returntype = .createSimilar(.width / 2, .height / 2)
        .doHalfSize(ref result)
        result.metadata = .metadata
        return result
    }
}
