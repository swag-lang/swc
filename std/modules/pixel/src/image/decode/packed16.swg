//! Format: Shared packed-pixel decoder support.
//! Supported: Expansion of 16-bit packed color and interleaving of planar samples for image codecs.
//! Not supported: This file does not recognize or decode a container format by itself.
//! Role: This file owns shared SIMD and scalar packed-pixel routines.
//
#global #[Swag.StrictSafety]
#global namespace PackedPixel

using Core, Core.Math

const Alpha32Mask = 0xFF000000_u32

const Expand5Low  = cast(Simd.U8x16, [0_u8, 8, 16, 25, 33, 41, 49, 58, 66, 74, 82, 90, 99, 107, 115, 123])
const Expand5High = cast(Simd.U8x16, [132_u8, 140, 148, 156, 165, 173, 181, 189, 197, 206, 214, 222, 230, 239, 247, 255])
const ReverseU16  = cast(Simd.U8x16, [14_u8, 15, 12, 13, 10, 11, 8, 9, 6, 7, 4, 5, 2, 3, 0, 1])

// Place the samples for one channel in one of the three adjacent RGB output vectors.
#[Swag.ConstExpr]
private func rgbShuffle(sampleBytes, channel, block: u64)->Simd.U8x16
{
    var table: [16] u8
    for index in table.count
    {
        let component = (block * 16 + index) / sampleBytes
        let pixel     = component / 3
        table[index] = component % 3 == channel ? cast(u8, pixel * sampleBytes + index % sampleBytes) : 0x80
    }

    return cast(Simd.U8x16, table)
}

// Writes 64 bytes.
#[Swag.Inline]
func storeQuads!{T, Pair}(target: [..] u8, r, g, b, a: Simd.U8x16)
{
    let red    = cast #bit(T, r)
    let green  = cast #bit(T, g)
    let blue   = cast #bit(T, b)
    let alpha  = cast #bit(T, a)
    let rgLow  = cast #bit(Pair, Simd.interleaveLow(red, green))
    let rgHigh = cast #bit(Pair, Simd.interleaveHigh(red, green))
    let baLow  = cast #bit(Pair, Simd.interleaveLow(blue, alpha))
    let baHigh = cast #bit(Pair, Simd.interleaveHigh(blue, alpha))
    Slice.storeAt(target, 0, cast #bit(Simd.U8x16, Simd.interleaveLow(rgLow, baLow)))
    Slice.storeAt(target, 16, cast #bit(Simd.U8x16, Simd.interleaveHigh(rgLow, baLow)))
    Slice.storeAt(target, 32, cast #bit(Simd.U8x16, Simd.interleaveLow(rgHigh, baHigh)))
    Slice.storeAt(target, 48, cast #bit(Simd.U8x16, Simd.interleaveHigh(rgHigh, baHigh)))
}

// Writes 48 bytes.
#[Swag.Inline]
func storeTriplets!{SAMPLE_BYTES: u64}(target: [..] u8, r, g, b: Simd.U8x16)
{
    const RgbR0 = rgbShuffle(SAMPLE_BYTES, 0, 0)
    const RgbG0 = rgbShuffle(SAMPLE_BYTES, 1, 0)
    const RgbB0 = rgbShuffle(SAMPLE_BYTES, 2, 0)
    const RgbR1 = rgbShuffle(SAMPLE_BYTES, 0, 1)
    const RgbG1 = rgbShuffle(SAMPLE_BYTES, 1, 1)
    const RgbB1 = rgbShuffle(SAMPLE_BYTES, 2, 1)
    const RgbR2 = rgbShuffle(SAMPLE_BYTES, 0, 2)
    const RgbG2 = rgbShuffle(SAMPLE_BYTES, 1, 2)
    const RgbB2 = rgbShuffle(SAMPLE_BYTES, 2, 2)
    Slice.storeAt(target, 0, Simd.shuffle(r, RgbR0) | Simd.shuffle(g, RgbG0) | Simd.shuffle(b, RgbB0))
    Slice.storeAt(target, 16, Simd.shuffle(r, RgbR1) | Simd.shuffle(g, RgbG1) | Simd.shuffle(b, RgbB1))
    Slice.storeAt(target, 32, Simd.shuffle(r, RgbR2) | Simd.shuffle(g, RgbG2) | Simd.shuffle(b, RgbB2))
}

#[Swag.Inline]
func storeTriplets16(target: [..] u8, first, second, third: Simd.U8x16)
{
    storeTriplets!{1}(target, first, second, third)
}

#[Swag.Inline]
func storeQuads16(target: [..] u8, first, second, third, fourth: Simd.U8x16)
{
    storeQuads!{Simd.U8x16, Simd.U16x8}(target, first, second, third, fourth)
}

#[Swag.Inline]
func expand5(value: Simd.U8x16)->Simd.U8x16
{
    let high = value > Simd.splat(15_u8)
    return Simd.select(high, Simd.shuffle(Expand5High, value), Simd.shuffle(Expand5Low, value))
}

func decodeRgb16RowImpl!{REVERSE: bool, GREEN6: bool, RGBA: bool}(source: [..] const u8, destination: [..] u8, pixelCount: u64)
{
    var from  = REVERSE ? pixelCount * 2 : 0_u64
    var at    = 0_u64
    var count = pixelCount

    // Expand complete SIMD blocks before handling the remaining pixels.
    while count >= 16
    {
        var lowPixels, highPixels: Simd.U16x8
        #static if REVERSE
        {
            from -= 32

            // Reverse word order within each block, and exchange the blocks.
            let highBytes = cast #bit(Simd.U8x16, Slice.loadAt!{Simd.U16x8}(source, from + 16))
            lowPixels = cast #bit(Simd.U16x8, Simd.shuffle(highBytes, ReverseU16))
            let lowBytes = cast #bit(Simd.U8x16, Slice.loadAt!{Simd.U16x8}(source, from))
            highPixels = cast #bit(Simd.U16x8, Simd.shuffle(lowBytes, ReverseU16))
        }
        else
        {
            lowPixels  = Slice.loadAt!{Simd.U16x8}(source, from)
            highPixels = Slice.loadAt!{Simd.U16x8}(source, from + 16)
            from       += 32
        }

        let b = expand5(Simd.packUnsigned(cast #bit(Simd.S16x8, (lowPixels & 31_u16)),
                                          cast #bit(Simd.S16x8, (highPixels & 31_u16))))
        var g: Simd.U8x16
        #static if GREEN6
        {
            let lowGreen  = ((((lowPixels >> 5) & 63_u16) * 259_u16) + 33_u16) >> 6
            let highGreen = ((((highPixels >> 5) & 63_u16) * 259_u16) + 33_u16) >> 6
            g = Simd.packUnsigned(cast #bit(Simd.S16x8, lowGreen), cast #bit(Simd.S16x8, highGreen))
        }
        else
        {
            g = expand5(Simd.packUnsigned(cast #bit(Simd.S16x8, ((lowPixels >> 5) & 31_u16)),
                                          cast #bit(Simd.S16x8, ((highPixels >> 5) & 31_u16))))
        }

        let redShift = GREEN6 ? 11 : 10
        let r        = expand5(Simd.packUnsigned(cast #bit(Simd.S16x8, ((lowPixels >> redShift) & 31_u16)),
                                                 cast #bit(Simd.S16x8, ((highPixels >> redShift) & 31_u16))))
        #static if RGBA
        {
            storeQuads16(destination[at to], r, g, b, Simd.splat(255_u8))
            at += 64
        }
        else
        {
            storeTriplets16(destination[at to], b, g, r)
            at += 48
        }

        count -= 16
    }

    while count
    {
        #static if REVERSE
        {
            from -= 2
        }

        let pixel  = cast(u32, Slice.loadAt!{u16}(source, from))
        let pixels = destination[at until at + (RGBA ? 4 : 3)]
        let blue   = cast(u8, (((pixel & 0x1F) * 255 + 15) / 31))
        let red    = cast(u8, ((((pixel >> (GREEN6 ? 11 : 10)) & 0x1F) * 255 + 15) / 31))
        #static if RGBA
        {
            pixels[0] = red
            pixels[2] = blue
            pixels[3] = 255
        }
        else
        {
            pixels[0] = blue
            pixels[2] = red
        }

        #static if GREEN6
        {
            pixels[1] = cast(u8, (((((pixel >> 5) & 0x3F) * 259) + 33) >> 6))
        }
        else
        {
            pixels[1] = cast(u8, ((((pixel >> 5) & 0x1F) * 255 + 15) / 31))
        }

        #static if not REVERSE
        {
            from += 2
        }

        at    += RGBA ? 4 : 3
        count -= 1
    }
}

func decodeBgr555Row(source: [..] const u8, destination: [..] u8, pixelCount: u64)
{
    decodeRgb16RowImpl!{false, false, false}(source, destination, pixelCount)
}

func decodeBgr555RowReversed(source: [..] const u8, destination: [..] u8, pixelCount: u64)
{
    decodeRgb16RowImpl!{true, false, false}(source, destination, pixelCount)
}

func decodeBgr565Row(source: [..] const u8, destination: [..] u8, pixelCount: u64)
{
    decodeRgb16RowImpl!{false, true, false}(source, destination, pixelCount)
}

func decodeRgb565ToRgbaRow(source: [..] const u8, destination: [..] u8, pixelCount: u64)
{
    decodeRgb16RowImpl!{false, true, true}(source, destination, pixelCount)
}

private struct Normalize16
{
    mask:        u16
    sourceShift: u8
    scale:       u16
    bias:        u16
    resultShift: u8
}

private func makeNormalize16(mask: u16, sourceShift, bits: u8)->Normalize16
{
    with var result: #returntype
    {
        .mask        = mask
        .sourceShift = sourceShift
        switch bits
        {
        case 1:
            .scale = 255

        case 2:
            .scale = 85

        case 3:
            .scale       = 73
            .resultShift = 1

        case 4:
            .scale = 17

        case 5:
            .scale       = 527
            .bias        = 23
            .resultShift = 6

        case 6:
            .scale       = 259
            .bias        = 33
            .resultShift = 6

        case 7:
            .scale       = 129
            .resultShift = 6

        case 8:
            .scale = 1
        }
    }

    return result
}

#[Swag.Inline]
private func normalize16(lowPixels, highPixels: Simd.U16x8, params: Normalize16)->Simd.U8x16
{
    let lowValues  = (((lowPixels & params.mask) >> params.sourceShift) * params.scale + params.bias) >> params.resultShift
    let highValues = (((highPixels & params.mask) >> params.sourceShift) * params.scale + params.bias) >> params.resultShift
    return Simd.packUnsigned(cast #bit(Simd.S16x8, lowValues), cast #bit(Simd.S16x8, highValues))
}

#[Swag.Inline]
private func normalize16(pixel: u16, params: Normalize16)->u8
{
    let channel = (pixel & params.mask) >> params.sourceShift
    let scaled  = channel * params.scale + params.bias
    return cast(u8, (scaled >> params.resultShift))
}

func decodeBgrMasked16Row(source: [..] const u8,
                          destination: [..] u8,
                          pixelCount: u64,
                          bMask: u16,
                          bShift,
                          bBits: u8,
                          gMask: u16,
                          gShift,
                          gBits: u8,
                          rMask: u16,
                          rShift,
                          rBits: u8)
{
    let bParams = makeNormalize16(bMask, bShift, bBits)
    let gParams = makeNormalize16(gMask, gShift, gBits)
    let rParams = makeNormalize16(rMask, rShift, rBits)
    var from    = 0_u64
    var at      = 0_u64
    var count   = pixelCount

    // Expand complete SIMD blocks before handling the remaining pixels.
    while count >= 16
    {
        let lowPixels  = Slice.loadAt!{Simd.U16x8}(source, from)
        let highPixels = Slice.loadAt!{Simd.U16x8}(source, from + 16)
        let b          = normalize16(lowPixels, highPixels, bParams)
        let g          = normalize16(lowPixels, highPixels, gParams)
        let r          = normalize16(lowPixels, highPixels, rParams)
        storeTriplets16(destination[at to], b, g, r)
        from  += 32
        at    += 48
        count -= 16
    }

    while count
    {
        let pixel  = Slice.loadAt!{u16}(source, from)
        let pixels = destination[at until at + 3]
        pixels[0] = normalize16(pixel, bParams)
        pixels[1] = normalize16(pixel, gParams)
        pixels[2] = normalize16(pixel, rParams)
        from      += 2
        at        += 3
        count     -= 1
    }
}

// Tells whether any 32-bit pixel of `bytes`, whose alpha is its last byte, has a nonzero alpha.
func hasPacked32Alpha(bytes: [..] const u8)->bool
{
    let count = bytes.count / 4
    if count and (Slice.loadAt!{u32}(bytes, 0) & Alpha32Mask)
    {
        return true
    }

    let alpha = Simd.splat(Alpha32Mask)
    let zero  = Simd.splat(0_u32)
    var x     = 0_u64
    while count - x >= 16
    {
        let block  = bytes[x * 4 until x * 4 + 64]
        let first  = Slice.loadAt!{Simd.U32x4}(block, 0) | Slice.loadAt!{Simd.U32x4}(block, 16)
        let second = Slice.loadAt!{Simd.U32x4}(block, 32) | Slice.loadAt!{Simd.U32x4}(block, 48)
        if Simd.anyTrue(((first | second) & alpha) != zero)
        {
            return true
        }

        x += 16
    }

    while count - x >= 4
    {
        if Simd.anyTrue((Slice.loadAt!{Simd.U32x4}(bytes, x * 4) & alpha) != zero)
        {
            return true
        }

        x += 4
    }

    for i in x until count
    {
        if Slice.loadAt!{u32}(bytes, i * 4) & Alpha32Mask
        {
            return true
        }
    }

    return false
}

func decodeBgra5551RowImpl!{REVERSE: bool}(source: [..] const u8, destination: [..] u8, pixelCount: u64, alphaFromBit: bool)
{
    var from  = REVERSE ? pixelCount * 2 : 0_u64
    var at    = 0_u64
    var count = pixelCount

    // Expand complete SIMD blocks before handling the remaining pixels.
    while count >= 16
    {
        var lowPixels, highPixels: Simd.U16x8
        #static if REVERSE
        {
            from -= 32

            // Reverse word order within each block, and exchange the blocks.
            let highBytes = cast #bit(Simd.U8x16, Slice.loadAt!{Simd.U16x8}(source, from + 16))
            lowPixels = cast #bit(Simd.U16x8, Simd.shuffle(highBytes, ReverseU16))
            let lowBytes = cast #bit(Simd.U8x16, Slice.loadAt!{Simd.U16x8}(source, from))
            highPixels = cast #bit(Simd.U16x8, Simd.shuffle(lowBytes, ReverseU16))
        }
        else
        {
            lowPixels  = Slice.loadAt!{Simd.U16x8}(source, from)
            highPixels = Slice.loadAt!{Simd.U16x8}(source, from + 16)
            from       += 32
        }

        let b = expand5(Simd.packUnsigned(cast #bit(Simd.S16x8, (lowPixels & 31_u16)),
                                          cast #bit(Simd.S16x8, (highPixels & 31_u16))))
        let g = expand5(Simd.packUnsigned(cast #bit(Simd.S16x8, ((lowPixels >> 5) & 31_u16)),
                                          cast #bit(Simd.S16x8, ((highPixels >> 5) & 31_u16))))
        let r = expand5(Simd.packUnsigned(cast #bit(Simd.S16x8, ((lowPixels >> 10) & 31_u16)),
                                          cast #bit(Simd.S16x8, ((highPixels >> 10) & 31_u16))))
        let alphaBits = Simd.packUnsigned(cast #bit(Simd.S16x8, (lowPixels >> 15)),
                                          cast #bit(Simd.S16x8, (highPixels >> 15)))
        var a = Simd.splat(255_u8)
        if alphaFromBit
        {
            a = alphaBits > Simd.splat(0_u8)
        }

        storeQuads16(destination[at to], b, g, r, a)
        at    += 64
        count -= 16
    }

    while count
    {
        #static if REVERSE
        {
            from -= 2
        }

        let pixel  = cast(u32, Slice.loadAt!{u16}(source, from))
        let pixels = destination[at until at + 4]
        pixels[0] = cast(u8, (((pixel & 0x1F) * 255 + 15) / 31))
        pixels[1] = cast(u8, ((((pixel >> 5) & 0x1F) * 255 + 15) / 31))
        pixels[2] = cast(u8, ((((pixel >> 10) & 0x1F) * 255 + 15) / 31))
        pixels[3] = alphaFromBit ? (pixel & 0x8000 ? 255_u8 : 0_u8) : 255_u8
        #static if not REVERSE
        {
            from += 2
        }

        at    += 4
        count -= 1
    }
}

func decodeBgra5551Row(source: [..] const u8, destination: [..] u8, pixelCount: u64, alphaFromBit: bool)
{
    decodeBgra5551RowImpl!{false}(source, destination, pixelCount, alphaFromBit)
}

func decodeBgra5551RowReversed(source: [..] const u8, destination: [..] u8, pixelCount: u64, alphaFromBit: bool)
{
    decodeBgra5551RowImpl!{true}(source, destination, pixelCount, alphaFromBit)
}
