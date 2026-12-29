//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns inverse DCT and sample reconstruction.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors, Core.Math

// Byte permutations that weave three channel vectors into eight RGB or BGR triplets.
//
// A table byte of 0x80 clears the destination byte, so the contribution of each source vector is
// combined with a bitwise or.

private
{
    const TripletLowFirstGreen  = cast(Math.Simd.U8x16, [0_u8, 8, 0x80, 1, 9, 0x80, 2, 10, 0x80, 3, 11, 0x80, 4, 12, 0x80, 5])
    const TripletLowLast        = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0, 0x80, 0x80, 1, 0x80, 0x80, 2, 0x80, 0x80, 3, 0x80, 0x80, 4, 0x80])
    const TripletHighFirstGreen = cast(Math.Simd.U8x16, [13_u8, 0x80, 6, 14, 0x80, 7, 15, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    const TripletHighLast       = cast(Math.Simd.U8x16, [0x80_u8, 5, 0x80, 0x80, 6, 0x80, 0x80, 7, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
}

// Replicates a row's luma samples across the three channels of the BGR image.
internal func expandGrayRow(output: [..] u8, input: [..] const u8, width: u64)
{
    using Math.Simd
    const Triplets0 = cast(U8x16, [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5])
    const Triplets1 = cast(U8x16, [5_u8, 5, 6, 6, 6, 7, 7, 7, 8, 8, 8, 9, 9, 9, 10, 10])
    const Triplets2 = cast(U8x16, [10_u8, 11, 11, 11, 12, 12, 12, 13, 13, 13, 14, 14, 14, 15, 15, 15])

    var x = 0_u64
    while x + 16 <= width
    {
        let samples = Slice.loadAt!{U8x16}(input, x)
        let target  = output[x * 3 until x * 3 + 48]
        Slice.storeAt(target, 0, shuffle(samples, Triplets0))
        Slice.storeAt(target, 16, shuffle(samples, Triplets1))
        Slice.storeAt(target, 32, shuffle(samples, Triplets2))
        x += 16
    }

    for column in x until width
    {
        let sample = input[column]
        Slice.storeAt(output, column * 3, [sample, sample, sample])
    }
}

// The chroma correction of one group of samples, broadcast over the pixels the group covers.
//
// A pixel is its luma sample plus these three values, so a subsampled chroma sample computes them
// once and every pixel it spans reads the same lane.
private struct ChromaBias
{
    rc: Math.Simd.S16x8
    gc: Math.Simd.S16x8
    bc: Math.Simd.S16x8
}

#[Swag.Inline]

private
{
    // Joins the low eight bytes of two planes into one vector.
    func joinLow8(low, high: Math.Simd.U8x16)->Math.Simd.U8x16
    {
        let joined = Math.Simd.interleaveLow(cast #bit(Math.Simd.U64x2, low), cast #bit(Math.Simd.U64x2, high))
        return cast #bit(Math.Simd.U8x16, joined)
    }

    // Loads sixteen samples, of which the conversions use the eight of one block. The sample buffer goes on far enough for the last one.
    func loadSamples(samples: [..] const u8, at: u64)->Math.Simd.U8x16 => Slice.loadAt!{Math.Simd.U8x16}(samples, at)

    // High-half multiplication plus the discarded high bit rounds exactly at 16 fractional bits.
    func roundedHigh(samples: Math.Simd.S16x8, factor: s16)->Math.Simd.S16x8
    {
        let weights = Math.Simd.splat(factor)
        let round   = cast #bit(Math.Simd.S16x8, cast #bit(Math.Simd.U16x8, samples * weights) >> 15)
        return Math.Simd.mulHigh(samples, weights) + round
    }

    // Work with undoubled chroma centered at zero. Split off whole multiples of 65536 so
    // the red and blue factors fit a signed 16-bit multiply. Sum the green terms before rounding.
    internal func chromaBias8Samples(cb, cr: Math.Simd.U8x16)->ChromaBias
    {
        using Math.Simd

        const Green = cast(S16x8, [cast(s16, FixCbToG), cast(s16, FixCrToG),
                                   cast(s16, FixCbToG), cast(s16, FixCrToG), cast(s16, FixCbToG), cast(s16, FixCrToG),
                                   cast(s16, FixCbToG), cast(s16, FixCrToG)])
        let blue    = cast #bit(S16x8, widenLow(cb)) - 128_s16
        let red     = cast #bit(S16x8, widenLow(cr)) - 128_s16
        let greenLo = (mulAddPairs(pairLow(blue, red), Green) + (1_s32 << 14)) >> 15
        var result: #returntype
        result.bc = roundedHigh(blue, cast(s16, 2 * FixCbToB - 2 * 65536)) + (blue << 1)
        result.rc = roundedHigh(red, cast(s16, 2 * FixCrToR - 65536)) + red
        let greenHi = (mulAddPairs(pairHigh(blue, red), Green) + (1_s32 << 14)) >> 15
        result.gc = packSigned(greenLo, greenHi)

        return result
    }

    func chromaBias8(samples: [..] const u8, cb, cr: u64)->ChromaBias => chromaBias8Samples(loadSamples(samples, cb), loadSamples(samples, cr))

    // Each sample of a chroma half serves two horizontally adjacent luma samples.
    func duplicateBias!{High: bool}(bias: ChromaBias)->ChromaBias
    {
        #static if High
        {
            return {pairHigh(bias.rc, bias.rc), pairHigh(bias.gc, bias.gc), pairHigh(bias.bc, bias.bc)}
        }
        else
        {
            return {pairLow(bias.rc, bias.rc), pairLow(bias.gc, bias.gc), pairLow(bias.bc, bias.bc)}
        }
    }

    // Writes the twenty-four bytes of eight interleaved pixels.
    func storeTriplets!{SecondRow: bool = false}(destination: [..] u8, at: u64, firstGreen, last: Math.Simd.U8x16)
    {
        // The second row occupies the upper half of the shared last-channel pack.
        const LastOffset = SecondRow ? 8_u8 : 0_u8
        let target = destination[at until at + 24]
        let rest   = Math.Simd.shuffle(firstGreen, TripletHighFirstGreen) | Math.Simd.shuffle(last, TripletHighLast + LastOffset)
        Slice.storeAt(target, 0, Math.Simd.shuffle(firstGreen, TripletLowFirstGreen) | Math.Simd.shuffle(last, TripletLowLast + LastOffset))
        Slice.storeAt(target, 16, cast #bit(Math.Simd.U64x2, rest)[0])
    }

    func multiplyLight(a, b: Math.Simd.U8x16)->Math.Simd.S16x8
    {
        using Math.Simd
        let biased = widenLow(a) * widenLow(b) + 128_u16
        return cast #bit(S16x8, (biased + (biased >> 8)) >> 8)
    }

    // Converts eight luma samples and their chroma corrections into eight packed pixels.
    //
    // The saturating narrowing is the clamp the conversion needs: a corrected sample outside the
    // byte range lands on its nearest end.
    internal func storeColorSamples!{Rgb: bool}(destination: [..] u8, at: u64, luma: Math.Simd.U8x16, bias: ChromaBias)
    {
        let y     = cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(luma))
        let first = Rgb ? bias.rc : bias.bc
        let last  = Rgb ? bias.bc : bias.rc
        storeTriplets(destination, at, Math.Simd.packUnsigned(y + first, y + bias.gc), Math.Simd.packUnsigned(y + last, y + last))
    }

    func storeColor!{Rgb: bool}(destination: [..] u8, at: u64, samples: [..] const u8, luma: u64, bias: ChromaBias)
        => storeColorSamples!{Rgb}(destination, at, loadSamples(samples, luma), bias)

    func storeColorPair!{Rgb: bool}(firstRow, secondRow: [..] u8, at: u64, samples: [..] const u8, luma: u64, red, green, blue: Math.Simd.S16x8)
    {
        using Math.Simd
        let y0    = cast #bit(S16x8, widenLow(loadSamples(samples, luma)))
        let y1    = cast #bit(S16x8, widenLow(loadSamples(samples, luma + 8)))
        let first = Rgb ? red : blue
        let last  = Rgb ? blue : red
        let ends  = packUnsigned(y0 + last, y1 + last)
        storeTriplets(firstRow, at, packUnsigned(y0 + first, y0 + green), ends)
        storeTriplets!{true}(secondRow, at, packUnsigned(y1 + first, y1 + green), ends)
    }
}

// The transform coefficients, paired the way a multiply-add of adjacent lanes consumes them.
//
// Each pair belongs to two input lines: the even part reads lines 0 and 4, then 2 and 6, and the
// odd part reads lines 1 and 3, then 5 and 7. Every constant below is the sum the scalar form of
// the transform reaches for that line, so both forms compute the same integers.

private
{
    const EvenSum        = cast(Math.Simd.S16x8, [8192_s16, 8192, 8192, 8192, 8192, 8192, 8192, 8192])
    const EvenDifference = cast(Math.Simd.S16x8, [8192_s16, -8192, 8192, -8192, 8192, -8192, 8192, -8192])
    const EvenUpper      = cast(Math.Simd.S16x8, [10703_s16, 4433, 10703, 4433, 10703, 4433, 10703, 4433])
    const EvenLower      = cast(Math.Simd.S16x8, [4433_s16, -10704, 4433, -10704, 4433, -10704, 4433, -10704])

    const Odd0From13 = cast(Math.Simd.S16x8, [2260_s16, -6436, 2260, -6436, 2260, -6436, 2260, -6436])
    const Odd0From57 = cast(Math.Simd.S16x8, [9633_s16, -11363, 9633, -11363, 9633, -11363, 9633, -11363])
    const Odd1From13 = cast(Math.Simd.S16x8, [6437_s16, -11362, 6437, -11362, 6437, -11362, 6437, -11362])
    const Odd1From57 = cast(Math.Simd.S16x8, [2261_s16, 9633, 2261, 9633, 2261, 9633, 2261, 9633])
    const Odd2From13 = cast(Math.Simd.S16x8, [9633_s16, -2259, 9633, -2259, 9633, -2259, 9633, -2259])
    const Odd2From57 = cast(Math.Simd.S16x8, [-11362_s16, -6436, -11362, -6436, -11362, -6436, -11362, -6436])
    const Odd3From13 = cast(Math.Simd.S16x8, [11363_s16, 9633, 11363, 9633, 11363, 9633, 11363, 9633])
    const Odd3From57 = cast(Math.Simd.S16x8, [6437_s16, 2260, 6437, 2260, 6437, 2260, 6437, 2260])
}

#[Swag.Inline]

private
{
    // Pairs the lanes of two vectors, low halves and high halves.
    func pairLow(x, y: Math.Simd.S16x8)->Math.Simd.S16x8  => cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(cast #bit(Math.Simd.U16x8, x), cast #bit(Math.Simd.U16x8, y)))
    func pairHigh(x, y: Math.Simd.S16x8)->Math.Simd.S16x8 => cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(cast #bit(Math.Simd.U16x8, x), cast #bit(Math.Simd.U16x8, y)))

    // Transposes eight lines of eight 16-bit lanes, so that a pass over lines becomes a pass over
    // lanes. It is the price of running the eight lines of a pass at once.
    func transpose(v: [..] Math.Simd.S16x8)
    {
        let a0 = pairLow(v[0], v[1])
        let a1 = pairHigh(v[0], v[1])
        let a2 = pairLow(v[2], v[3])
        let a3 = pairHigh(v[2], v[3])
        let a4 = pairLow(v[4], v[5])
        let a5 = pairHigh(v[4], v[5])
        let a6 = pairLow(v[6], v[7])
        let a7 = pairHigh(v[6], v[7])

        let b0 = Math.Simd.interleaveLow(cast #bit(Math.Simd.U32x4, a0), cast #bit(Math.Simd.U32x4, a2))
        let b1 = Math.Simd.interleaveHigh(cast #bit(Math.Simd.U32x4, a0), cast #bit(Math.Simd.U32x4, a2))
        let b2 = Math.Simd.interleaveLow(cast #bit(Math.Simd.U32x4, a1), cast #bit(Math.Simd.U32x4, a3))
        let b3 = Math.Simd.interleaveHigh(cast #bit(Math.Simd.U32x4, a1), cast #bit(Math.Simd.U32x4, a3))
        let b4 = Math.Simd.interleaveLow(cast #bit(Math.Simd.U32x4, a4), cast #bit(Math.Simd.U32x4, a6))
        let b5 = Math.Simd.interleaveHigh(cast #bit(Math.Simd.U32x4, a4), cast #bit(Math.Simd.U32x4, a6))
        let b6 = Math.Simd.interleaveLow(cast #bit(Math.Simd.U32x4, a5), cast #bit(Math.Simd.U32x4, a7))
        let b7 = Math.Simd.interleaveHigh(cast #bit(Math.Simd.U32x4, a5), cast #bit(Math.Simd.U32x4, a7))

        v[0] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(cast #bit(Math.Simd.U64x2, b0), cast #bit(Math.Simd.U64x2, b4)))
        v[1] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(cast #bit(Math.Simd.U64x2, b0), cast #bit(Math.Simd.U64x2, b4)))
        v[2] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(cast #bit(Math.Simd.U64x2, b1), cast #bit(Math.Simd.U64x2, b5)))
        v[3] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(cast #bit(Math.Simd.U64x2, b1), cast #bit(Math.Simd.U64x2, b5)))
        v[4] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(cast #bit(Math.Simd.U64x2, b2), cast #bit(Math.Simd.U64x2, b6)))
        v[5] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(cast #bit(Math.Simd.U64x2, b2), cast #bit(Math.Simd.U64x2, b6)))
        v[6] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(cast #bit(Math.Simd.U64x2, b3), cast #bit(Math.Simd.U64x2, b7)))
        v[7] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(cast #bit(Math.Simd.U64x2, b3), cast #bit(Math.Simd.U64x2, b7)))
    }

    // Only the first four frequencies survive the first pass of a low-frequency block.
    func transposeFirstFour(v: [..] Math.Simd.S16x8)
    {
        let first  = cast #bit(Math.Simd.U32x4, pairLow(v[0], v[1]))
        let second = cast #bit(Math.Simd.U32x4, pairLow(v[2], v[3]))
        let third  = cast #bit(Math.Simd.U32x4, pairLow(v[4], v[5]))
        let fourth = cast #bit(Math.Simd.U32x4, pairLow(v[6], v[7]))
        let low0   = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveLow(first, second))
        let low1   = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveLow(third, fourth))
        let high0  = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveHigh(first, second))
        let high1  = cast #bit(Math.Simd.U64x2, Math.Simd.interleaveHigh(third, fourth))
        v[0] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(low0, low1))
        v[1] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(low0, low1))
        v[2] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveLow(high0, high1))
        v[3] = cast #bit(Math.Simd.S16x8, Math.Simd.interleaveHigh(high0, high1))
    }

    // Add the bias to the even terms shared by all eight results. The caller applies
    // the shift and saturation for its pass.
    func transformHalf!{LowBand: bool}(pair04, pair26, pair13, pair57: Math.Simd.S16x8, bias: Math.Simd.S32x4, result: [..] Math.Simd.S32x4)
    {
        let tmp0 = Math.Simd.mulAddPairs(pair04, EvenSum) + bias
        let tmp1 = LowBand ? tmp0 : Math.Simd.mulAddPairs(pair04, EvenDifference) + bias
        let tmp3 = Math.Simd.mulAddPairs(pair26, EvenUpper)
        let tmp2 = Math.Simd.mulAddPairs(pair26, EvenLower)

        let tmp10 = tmp0 + tmp3
        let tmp13 = tmp0 - tmp3
        let tmp11 = tmp1 + tmp2
        let tmp12 = tmp1 - tmp2

        let zero = Math.Simd.splat(0_s32)
        let odd0 = Math.Simd.mulAddPairs(pair13, Odd0From13) + (LowBand ? zero : Math.Simd.mulAddPairs(pair57, Odd0From57))
        let odd1 = Math.Simd.mulAddPairs(pair13, Odd1From13) + (LowBand ? zero : Math.Simd.mulAddPairs(pair57, Odd1From57))
        let odd2 = Math.Simd.mulAddPairs(pair13, Odd2From13) + (LowBand ? zero : Math.Simd.mulAddPairs(pair57, Odd2From57))
        let odd3 = Math.Simd.mulAddPairs(pair13, Odd3From13) + (LowBand ? zero : Math.Simd.mulAddPairs(pair57, Odd3From57))

        result[0] = tmp10 + odd3
        result[7] = tmp10 - odd3
        result[1] = tmp11 + odd2
        result[6] = tmp11 - odd2
        result[2] = tmp12 + odd1
        result[5] = tmp12 - odd1
        result[3] = tmp13 + odd0
        result[4] = tmp13 - odd0
    }

    // Runs one pass over the eight lines held in `v`, into the two halves of the result.
    func transformLines(v: [..] Math.Simd.S16x8, bias: Math.Simd.S32x4, low, high: [..] Math.Simd.S32x4)
    {
        transformHalf!{false}(pairLow(v[0], v[4]), pairLow(v[2], v[6]), pairLow(v[1], v[3]), pairLow(v[5], v[7]), bias, low)
        transformHalf!{false}(pairHigh(v[0], v[4]), pairHigh(v[2], v[6]), pairHigh(v[1], v[3]), pairHigh(v[5], v[7]), bias, high)
    }

    func transformLowBandHalf!{Upper: bool}(v: [..] Math.Simd.S16x8, bias: Math.Simd.S32x4, result: [..] Math.Simd.S32x4)
    {
        let zero = Math.Simd.splat(0_s16)
        #static if Upper
        {
            transformHalf!{true}(pairHigh(v[0], zero), pairHigh(v[2], zero), pairHigh(v[1], v[3]), zero, bias, result)
        }
        else
        {
            transformHalf!{true}(pairLow(v[0], zero), pairLow(v[2], zero), pairLow(v[1], v[3]), zero, bias, result)
        }
    }
}

impl Decoder
{
    // Turns one dequantized block into eight-bit samples.
    //
    // This is the integer transform of the specification, run on all eight lines at once: the pass
    // over lines keeps two extra fraction bits, and the pass over columns removes them together
    // with the eight bits of the transform itself. The entropy stage already transposes the
    // coefficients, so the second pass needs the only transpose here.
    func idct(data: [..] const s16, buf: [..] u8)
    {
        // A block that carries nothing but its average is the common case of a photograph, and the
        // whole transform then reduces to one repeated sample.
        const AcOnly = cast(Math.Simd.U16x8, [0_u16, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF])
        var ac = Slice.loadAt!{Math.Simd.U16x8}(data) & AcOnly
        for i in 1_u64 to 7
        {
            ac |= Slice.loadAt!{Math.Simd.U16x8}(data, i * 8)
        }

        if Math.Simd.allTrue(ac == Math.Simd.splat(0_u16))
        {
            idctFlat(data[0], buf)
        }
        else
        {
            idctFull!{false}(data, buf)
        }
    }

    #[Swag.Inline]
    func idctFlat(dc: s16, buf: [..] u8)
    {
        // The pass over lines would have scaled the average before the pass over columns
        // removed that scale again, and it stores the product as a sixteen-bit value.
        let scaled = cast(s32, cast #wrap(s16, cast(s32, dc) << Pass1Bits))
        let flat   = Math.Simd.splat(clamp(descale(scaled, Pass1Bits + 3) + 128))
        for i in 4_u64
        {
            Slice.storeAt(buf, i * 16, flat)
        }
    }

    func idctFull!{LowBand: bool}(data: [..] const s16, buf: [..] u8)
    {
        var v:    [8] Math.Simd.S16x8
        var low:  [8] Math.Simd.S32x4
        var high: [8] Math.Simd.S32x4

        // The pass over lines keeps the two extra fraction bits the second pass will remove.
        let linePass   = ConstBits - Pass1Bits
        let lineBias   = Math.Simd.splat(1_s32 << (linePass - 1))
        let columnPass = ConstBits + Pass1Bits + 3

        // The column bias combines rounding and the level shift to unsigned samples.
        // The sum of absolute weights is at most 61214, so with s16 inputs the
        // biased sum fits s32 and its shifted result fits s16.
        let columnBias = Math.Simd.splat((128_s32 << columnPass) + (1_s32 << (columnPass - 1)))
        #static if LowBand
        {
            for i in 4
            {
                v[i] = Slice.loadAt!{Math.Simd.S16x8}(data, cast(u64, i) * 8)
            }

            transformLowBandHalf!{false}(v, lineBias, low)
            let zero = Math.Simd.splat(0_s32)
            for i in 8
            {
                v[i] = Math.Simd.packSigned(low[i] >> linePass, zero)
            }

            transposeFirstFour(v)
            transformLowBandHalf!{false}(v, columnBias, low)
            transformLowBandHalf!{true}(v, columnBias, high)
        }
        else
        {
            for i in 8
            {
                v[i] = Slice.loadAt!{Math.Simd.S16x8}(data, cast(u64, i) * 8)
            }

            transformLines(v, lineBias, low, high)
            for i in 8
            {
                v[i] = Math.Simd.packSigned(low[i] >> linePass, high[i] >> linePass)
            }

            transpose(v)
            transformLines(v, columnBias, low, high)
        }

        // Saturating narrowing clamps the column results to eight-bit samples.
        for pair in 4
        {
            let first  = pair * 2
            let second = first + 1
            let row0   = Math.Simd.packSigned(low[first] >> columnPass, high[first] >> columnPass)
            let row1   = Math.Simd.packSigned(low[second] >> columnPass, high[second] >> columnPass)
            Slice.storeAt(buf, cast(u64, pair) * 16, Math.Simd.packUnsigned(row0, row1))
        }
    }

    mtd findEoi() fail
        where ends .metadata
    {
        if not .progressiveFlag
        {
            .primeMarkerBits()
            let marker = try .processMarkers()
            if marker != .M_EOI
            {
                fail InvalidFormatError{"JPEG scan is not followed by the end-of-image marker"}
            }

            if .lastMarkerSynthetic
            {
                fail InvalidFormatError{"JPEG data ends before the end-of-image marker"}
            }
        }

        .totalBytesRead -= .inBufLeft
    }

    // Returns the line of a row of MCUs that comes next.
    #[Swag.Inline]
    mtd const lineInMcu()->u64 => cast(u64, .maxMcuSizeY - .mcuLinesLeft)

    mtd convertGrayscale(output: [..] u8)
    {
        let samples = .sampleBuf.toSlice()
        let row     = .lineInMcu()
        for mcu in cast(u64, .maxMcusPerRow)
        {
            Slice.storeAt(output, mcu * 8, Slice.loadAt!{u64}(samples, mcu * 64 + row * 8))
        }
    }

    mtd convertH1V1!{Rgb: bool}(output: [..] u8, clipTail: bool)
    {
        let samples    = .sampleBuf.toSlice()
        let planeBytes = cast(u64, .compSampV[0]) * 64
        let mcuBytes   = 3 * planeBytes
        var luma       = .lineInMcu() * 8
        let full       = cast(u64, .maxMcusPerRow - cast(s32, clipTail))
        for mcu in full
        {
            storeColor!{Rgb}(output, mcu * 24, samples, luma, chromaBias8(samples, luma + planeBytes, luma + 2 * planeBytes))
            luma += mcuBytes
        }

        if clipTail
        {
            var last: [24] u8
            storeColor!{Rgb}(last, 0, samples, luma, chromaBias8(samples, luma + planeBytes, luma + 2 * planeBytes))
            let tail = output[full * 24 to]
            Slice.copy(tail, last[until tail.count])
        }
    }

    mtd convertRgbH1V1!{Rgb: bool}(output: [..] u8)
    {
        let samples = .sampleBuf.toSlice()
        var source  = .lineInMcu() * 8
        for mcu in cast(u64, .maxMcusPerRow)
        {
            const First = Rgb ? 0_u64 : 128_u64
            const Last  = 128 - First
            let firstGreen = joinLow8(loadSamples(samples, source + First), loadSamples(samples, source + 64))
            storeTriplets(output, mcu * 24, firstGreen, loadSamples(samples, source + Last))
            source += 64 * 3
        }
    }

    // Map the eight consecutive samples in an unsubsampled ink row.
    #[Inline]
    mtd mappedInkRow(source: [..] const u8, at, component: u64)->Math.Simd.U8x16
    {
        let table  = .cmykSamples[component][0 to]
        let stored = source[at until at + 8]
        var mapped: [16] u8
        for lane in 8
        {
            mapped[lane] = table[stored[lane]]
        }

        return cast(Math.Simd.U8x16, mapped)
    }

    mtd convertMappedCmykH1V1!{Rgb: bool, Simple: bool}(output: [..] u8)
    {
        using Math.Simd

        const First = Rgb ? 0_u64 : 2_u64
        const Last  = 2 - First
        let firstMask = splat(.cmykMasks[First])
        let greenMask = splat(.cmykMasks[1])
        let lastMask  = splat(.cmykMasks[Last])
        let blackMask = splat(.cmykMasks[3])
        let samples   = .sampleBuf.toSlice()
        var source    = .lineInMcu() * 8
        for mcu in cast(u64, .maxMcusPerRow)
        {
            var black, first, green, last: U8x16
            #static if Simple
            {
                black = loadSamples(samples, source + 192) ^ blackMask
                first = loadSamples(samples, source + First * 64) ^ firstMask
                green = loadSamples(samples, source + 64) ^ greenMask
                last  = loadSamples(samples, source + Last * 64) ^ lastMask
            }
            else
            {
                black = .mappedInkRow(samples, source + 192, 3)
                first = .mappedInkRow(samples, source + First * 64, First)
                green = .mappedInkRow(samples, source + 64, 1)
                last  = .mappedInkRow(samples, source + Last * 64, Last)
            }

            let end = multiplyLight(last, black)
            storeTriplets(output, mcu * 24, packUnsigned(multiplyLight(first, black), multiplyLight(green, black)), packUnsigned(end, end))
            source += 256
        }
    }

    // Turns one row of a four-component unit into packed colour triplets.
    //
    // The samples are the inks of a printed page, and each channel is the light that its ink and the
    // black ink both let through. `cmykMasks` turns a stored sample into that light.
    mtd convertCmykH1V1!{Rgb: bool}(output: [..] u8)
    {
        if .simpleCmyk
        {
            .convertMappedCmykH1V1!{Rgb, true}(output)
        }
        else
        {
            .convertMappedCmykH1V1!{Rgb, false}(output)
        }
    }

    mtd convertH1V2!{Rgb: bool}(output0, output1: [..] u8)
    {
        let samples = .sampleBuf.toSlice()
        let row     = .lineInMcu()
        for mcu in cast(u64, .maxMcusPerRow)
        {
            // One chroma row feeds both luma rows of the minimum coded unit. The second luma block follows the first one.
            let luma = mcu * 256 + row * 8
            let cb   = mcu * 256 + 64 * 2 + (row >> 1) * 8
            let bias = chromaBias8(samples, cb, cb + 64)
            storeColor!{Rgb}(output0, mcu * 24, samples, luma, bias)
            storeColor!{Rgb}(output1, mcu * 24, samples, luma + 8, bias)
        }
    }

    mtd convertH2V1!{Rgb: bool}(output: [..] u8)
    {
        let row              = .lineInMcu()
        let blockRow         = row >> 3
        let sampleOffset     = (row & 7) * 8
        let chromaPlaneBytes = cast(u64, .compSampV[0]) * 64
        let mcuBytes         = cast(u64, .maxBlocksPerMcu) * 64
        let samples          = .sampleBuf.toSlice()
        var luma             = blockRow * 128 + sampleOffset
        var cb               = 2 * chromaPlaneBytes + blockRow * 64 + sampleOffset

        for mcu in cast(u64, .maxMcusPerRow)
        {
            // The matching chroma row covers two horizontally adjacent luma blocks.
            let bias = chromaBias8(samples, cb, cb + chromaPlaneBytes)
            storeColor!{Rgb}(output, mcu * 48, samples, luma, duplicateBias!{false}(bias))
            storeColor!{Rgb}(output, mcu * 48 + 24, samples, luma + 64, duplicateBias!{true}(bias))
            luma += mcuBytes
            cb   += mcuBytes
        }
    }

    // Converts the lines of one unit to the byte `at` of the `lines` rows of `output` that end before the row `end`.
    func convert422Mcu!{Rgb: bool}(output: *const Swag.Tile!{u8}, end, lines, at, columns: u64, samples: [..] const u8)
    {
        for line in lines
        {
            let row   = (deref output)[end - 1 - line]
            let luma  = line * 8
            let bias  = chromaBias8(samples, luma + 128, luma + 192)
            let left  = duplicateBias!{false}(bias)
            let right = duplicateBias!{true}(bias)
            if columns == 16
            {
                storeColor!{Rgb}(row, at, samples, luma, left)
                storeColor!{Rgb}(row, at + 24, samples, luma + 64, right)
            }
            else
            {
                var last: [48] u8
                storeColor!{Rgb}(last, 0, samples, luma, left)
                storeColor!{Rgb}(last, 24, samples, luma + 64, right)
                Slice.copy(row[at until at + columns * 3], last[until columns * 3])
            }
        }
    }

    #[Swag.Inline]
    func storeH2V2!{Rgb: bool}(row0, row1: [..] u8, at: u64, samples: [..] const u8, luma, cb: u64)
    {
        // The same eight chroma corrections feed sixteen pixels in both luma rows.
        let bias  = chromaBias8(samples, cb, cb + 64)
        let red   = bias.rc
        let green = bias.gc
        let blue  = bias.bc
        storeColorPair!{Rgb}(row0, row1, at, samples, luma,
                             pairLow(red, red), pairLow(green, green), pairLow(blue, blue))
        storeColorPair!{Rgb}(row0, row1, at + 24, samples, luma + 64,
                             pairHigh(red, red), pairHigh(green, green), pairHigh(blue, blue))
    }

    mtd convertH2V2!{Rgb: bool}(output0, output1: [..] u8, clipTail: bool)
    {
        let samples = .sampleBuf.toSlice()
        let row     = .lineInMcu()
        var luma    = (row >> 3) * 128 + (row & 7) * 8
        var cb      = 64 * 4 + (row >> 1) * 8
        let full    = cast(u64, .maxMcusPerRow - cast(s32, clipTail))
        for mcu in full
        {
            storeH2V2!{Rgb}(output0, output1, mcu * 48, samples, luma, cb)
            luma += 64 * 6
            cb   += 64 * 6
        }

        if clipTail
        {
            let bytes = cast(u64, .realDestBytesPerScanLine) - full * 48
            var last0, last1: [48] u8
            storeH2V2!{Rgb}(last0, last1, 0, samples, luma, cb)
            Slice.copy(output0[full * 48 until full * 48 + bytes], last0[until bytes])
            Slice.copy(output1[full * 48 until full * 48 + bytes], last1[until bytes])
        }
    }

    // For each group of eight output pixels, load the component block that covers it and
    // repeat its samples according to the horizontal ratio. The frame validated that every
    // ratio divides the MCU sampling grid, so a group never spans two component blocks.
    mtd genericRowLayout()->struct {offsets: [4][4] u32, indices: [4][4] Math.Simd.U8x16, mcuBytes: u64}
    {
        using Math.Simd
        var result: #returntype

        let row = .maxMcuSizeY - .mcuLinesLeft
        let maxSamplingH = .maxMcuSizeX / 8
        let maxSamplingV = .maxMcuSizeY / 8
        var blockBase: s32
        for component in .compsInFrame
        {
            let samplingH       = .compSampH[component]
            let samplingV       = .compSampV[component]
            let horizontalRatio = maxSamplingH / samplingH
            let componentY      = row * samplingV / maxSamplingV
            let rowOffset       = (blockBase + (componentY >> 3) * samplingH) * 64 + (componentY & 7) * 8
            for group in maxSamplingH
            {
                let x = group * 8
                result.offsets[group][component] = cast(u32, rowOffset + ((x / horizontalRatio) >> 3) * 64)
                var lanes: [16] u8
                for lane in 8
                {
                    lanes[lane] = cast(u8, (((x + lane) / horizontalRatio) & 7))
                }

                result.indices[group][component] = cast #bit(U8x16, lanes)
            }

            blockBase += samplingH * samplingV
        }

        result.mcuBytes = cast(u64, blockBase) * 64
        return result
    }

    mtd convertGeneric!{Rgb: bool, KeepSamples: bool}(output: [..] u8)
    {
        using Math.Simd
        let layout  = .genericRowLayout()
        let groups  = .maxMcuSizeX / 8
        let samples = .sampleBuf.toSlice()
        var at      = 0_u64     // Next byte of the row.
        var mcu     = 0_u64
        for _ in .maxMcusPerRow
        {
            for group in groups
            {
                let first  = shuffle(loadSamples(samples, mcu + layout.offsets[group][0]), layout.indices[group][0])
                let second = shuffle(loadSamples(samples, mcu + layout.offsets[group][1]), layout.indices[group][1])
                let last   = shuffle(loadSamples(samples, mcu + layout.offsets[group][2]), layout.indices[group][2])
                #static if KeepSamples
                {
                    storeTriplets(output, at, joinLow8(Rgb ? first : last, second), Rgb ? last : first)
                }
                else
                {
                    storeColorSamples!{Rgb}(output, at, first, chromaBias8Samples(second, last))
                }

                at += 24
            }

            mcu += layout.mcuBytes
        }
    }

    mtd convertCmykGeneric!{Rgb: bool}(output: [..] u8)
    {
        using Math.Simd

        let layout    = .genericRowLayout()
        let groups    = .maxMcuSizeX / 8
        let chromatic = .adobeTransform == 2
        let samples   = .sampleBuf.toSlice()
        var at        = 0_u64     // Next byte of the row.
        var mcu       = 0_u64
        for _ in .maxMcusPerRow
        {
            for group in groups
            {
                var channels: [4] U8x16
                for component in 4
                {
                    channels[component] = shuffle(loadSamples(samples, mcu + layout.offsets[group][component]), layout.indices[group][component])
                }

                // The stored chromatic samples are the complement of the transformed colors.
                if chromatic
                {
                    let luma = cast #bit(S16x8, widenLow(channels[0]))
                    let bias = chromaBias8Samples(channels[1], channels[2])
                    channels[0] = ~packUnsigned(luma + bias.rc, luma + bias.rc)
                    channels[1] = ~packUnsigned(luma + bias.gc, luma + bias.gc)
                    channels[2] = ~packUnsigned(luma + bias.bc, luma + bias.bc)
                }

                var colorKeyOutside = splat(0_u8)
                if .hasCmykColorKey and .cmykColorKeyCanMatch
                {
                    for component in 4
                    {
                        let lower = splat(.cmykColorKeyMinimum[component])
                        let upper = splat(.cmykColorKeyMaximum[component])
                        colorKeyOutside |= subSaturating(lower, channels[component]) | subSaturating(channels[component], upper)
                    }
                }

                const First = Rgb ? 0 : 2
                const Last  = 2 - First
                if .simpleCmyk
                {
                    for component in 4
                    {
                        channels[component] ^= splat(.cmykMasks[component])
                    }
                }
                else
                {
                    for component in 4
                    {
                        var mapped: [16] u8
                        for lane in 8
                        {
                            mapped[lane] = .cmykSamples[component][channels[component][lane]]
                        }

                        channels[component] = cast(U8x16, mapped)
                    }
                }

                let black = channels[3]
                if .keepsInks
                {
                    let target = output[at until at + 32]
                    for lane in 8
                    {
                        for component in 4
                        {
                            target[lane * 4 + component] = channels[component][lane]
                        }
                    }
                }
                else if .hasCmykColorKey
                {
                    let first  = packUnsigned(multiplyLight(channels[First], black), multiplyLight(channels[First], black))
                    let green  = packUnsigned(multiplyLight(channels[1], black), multiplyLight(channels[1], black))
                    let last   = packUnsigned(multiplyLight(channels[Last], black), multiplyLight(channels[Last], black))
                    let target = output[at until at + 32]
                    const FirstOffset = Rgb ? 2_u64 : 0_u64
                    const LastOffset  = 2 - FirstOffset
                    for lane in 8
                    {
                        target[lane * 4 + FirstOffset] = first[lane]
                        target[lane * 4 + 1]           = green[lane]
                        target[lane * 4 + LastOffset]  = last[lane]
                        target[lane * 4 + 3]           = .cmykColorKeyCanMatch and colorKeyOutside[lane] == 0 ? 0 : 255
                    }
                }
                else
                {
                    let end = multiplyLight(channels[Last], black)
                    storeTriplets(output, at, packUnsigned(multiplyLight(channels[First], black), multiplyLight(channels[1], black)), packUnsigned(end, end))
                }

                at += .hasCmykColorKey ? 32 : 24
            }

            mcu += layout.mcuBytes
        }
    }
}
