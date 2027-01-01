#global #[Swag.StrictSafety]

//! Format: unsigned BC4 block compression.
//! Role: Encodes one channel of one four-by-four block.

#global namespace TextureBlocks

using Core, Core.Math

private const WholeWeights: [8] u32 = [7, 0, 6, 5, 4, 3, 2, 1]
private const InnerWeights: [6] u32 = [0, 5, 1, 2, 3, 4]

// A byte shuffle can select all sixteen codes at once when the offsets
// fit in four bits. Keep the first code on ties, including repeated entries.
private func narrowCodes(weights: [..] const u32, divisor: u32)->[16] Simd.U8x16
{
    var result: #returntype
    for span in 16_u32
    {
        for value in 0_u32 to span
        {
            var best = Swag.S32.Max
            for weight, index in weights
            {
                let delta = cast(s32, value) - cast(s32, span * weight / divisor)
                if delta * delta < best
                {
                    best = delta * delta
                    result[span][value] = cast(u8, index)
                }
            }
        }
    }

    return result
}

private const Narrow      = #run narrowCodes(WholeWeights, 7)
private const NarrowInner = #run narrowCodes(InnerWeights, 5)

// The low half holds the last offset below each threshold. The high
// half holds the decoded offsets indexed by code. Translating by the
// lower endpoint preserves interpolation rounding for both palettes.
private func paletteRows(weights: [..] const u32, divisor: u32)->[256] Simd.U8x16
{
    var result: #returntype
    for span in 256_u32
    {
        for weight, code in weights
        {
            result[span][8 + code] = cast(u8, span * weight / divisor)
        }

        if span < 16
        {
            continue
        }

        for i in 7_u32
        {
            if i >= divisor
            {
                result[span][i] = 255
                continue
            }

            // At a midpoint choose the smaller code. The whole palette
            // descends after code one and the inner palette ascends.
            let roundUp = divisor == 7 ? i != 0 : i == 4
            let left    = span * i / divisor
            let right   = span * (i + 1) / divisor
            result[span][i] = cast(u8, (left + right - (roundUp ? 1_u32 : 0_u32)) / 2)
        }
    }

    return result
}

private const Whole = #run paletteRows(WholeWeights, 7)
private const Inner = #run paletteRows(InnerWeights, 5)

#[Swag.Inline]
private func bc4Codes!{INNER: bool}(offsets: Simd.U8x16, span: u8)->Simd.U8x16
{
    if span < 16
    {
        return Simd.shuffle(INNER ? NarrowInner[span] : Narrow[span], offsets)
    }

    const FullCodes:  Simd.U8x16 = [1, 7, 6, 5, 4, 3, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    const InnerCodes: Simd.U8x16 = [0, 2, 3, 4, 5, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    let limits = INNER ? Inner[span] : Whole[span]
    let half   = (offsets > Simd.splat(limits[3])) & 4
    let pair   = half | ((offsets > Simd.shuffle(limits, half + 1)) & 2)
    let rank   = pair | ((offsets > Simd.shuffle(limits, pair)) & 1)
    return Simd.shuffle(INNER ? InnerCodes : FullCodes, rank)
}

private func squaredError(samples, decoded: Simd.U8x16)->s32
{
    using Simd
    let lo = cast #bit(S16x8, widenLow(samples)) - cast #bit(S16x8, widenLow(decoded))
    let hi = cast #bit(S16x8, widenHigh(samples)) - cast #bit(S16x8, widenHigh(decoded))
    return sum(mulAddPairs(lo, lo) + mulAddPairs(hi, hi))
}

// Each pair fits in six bits and each row in twelve. Both multiply-add
// stages are exact even with the signed saturation of the byte operation.
#[Swag.Inline]
private func packCodes(codes: Simd.U8x16)->u64
{
    const Pairs: Simd.S8x16 = [1, 8, 1, 8, 1, 8, 1, 8, 1, 8, 1, 8, 1, 8, 1, 8]
    const Rows:  Simd.S16x8 = [1, 64, 1, 64, 1, 64, 1, 64]
    let rows = Simd.mulAddPairs(Simd.mulAddPairs(codes, Pairs), Rows)
    return (cast(u64, rows.x) << 16) | (cast(u64, rows.y) << 28) |
           (cast(u64, rows.z) << 40) | (cast(u64, rows.w) << 52)
}

// Writes the channel at bit offset `SHIFT` as one BC4 block, fitting an eight-value palette and, when there are extremes,
// considering the palette that reserves two entries for 0 and 255.
func encodeBc4Block!{SHIFT: u32}(pixels: [16] u32, target: [..] u8)
{
    let a      = cast #bit(Simd.S32x4, (Slice.loadAt!{Simd.U32x4}(pixels) >> SHIFT) & 255)
    let b      = cast #bit(Simd.S32x4, (Slice.loadAt!{Simd.U32x4}(pixels, 4) >> SHIFT) & 255)
    let c      = cast #bit(Simd.S32x4, (Slice.loadAt!{Simd.U32x4}(pixels, 8) >> SHIFT) & 255)
    let d      = cast #bit(Simd.S32x4, (Slice.loadAt!{Simd.U32x4}(pixels, 12) >> SHIFT) & 255)
    let values = Simd.packUnsigned(Simd.packSigned(a, b), Simd.packSigned(c, d))
    encodeBc4Samples(values, target)
}

func encodeBc4Samples(values: Simd.U8x16, target: [..] u8)
{
    let low  = Simd.minimum(values)
    let high = Simd.maximum(values)
    let ends = cast(u64, high) | (cast(u64, low) << 8)
    if low == high
    {
        Slice.storeAt(target, 0, ends)
        return
    }

    let span = high - low
    if span <= 7 or (low != 0 and high != 255)
    {
        let codes = bc4Codes!{false}(values - Simd.splat(low), span)
        Slice.storeAt(target, 0, ends | packCodes(codes))
        return
    }

    Slice.storeAt(target, 0, fitReserved(values, low, span, ends))
}

// Compare errors only when an endpoint can use a reserved selector.
// A nonzero error guarantees an interior sample for the second fit.
private func fitReserved(values: Simd.U8x16, low, span: u8, ends: u64)->u64
{
    let offsets = values - Simd.splat(low)
    let codes   = bc4Codes!{false}(offsets, span)
    let error   = squaredError(offsets, Simd.shuffle(Whole[span], codes + 8))
    if error
    {
        // Map both extremes to offset zero for scoring. Their reserved
        // selectors reproduce them exactly, independent of the inner span.
        let zeros   = values == 0
        let ones    = values == 255
        let first   = Simd.minimum(values | zeros)
        let last    = Simd.maximum(values & (values != 255))
        let range   = last - first
        let samples = Simd.subSaturating(values, Simd.splat(first)) & (values != 255)
        let inner   = bc4Codes!{true}(samples, range)
        let decoded = Simd.shuffle(Inner[range], inner + 8)
        if squaredError(samples, decoded) < error
        {
            let selected = Simd.select(zeros, Simd.splat(6_u8), Simd.select(ones, Simd.splat(7_u8), inner))
            let palette  = cast(u64, first) | (cast(u64, last) << 8)
            return palette | packCodes(selected)
        }
    }

    return ends | packCodes(codes)
}
