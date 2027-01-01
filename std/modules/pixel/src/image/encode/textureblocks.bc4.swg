#global #[Swag.StrictSafety]

//! Format: unsigned BC4 block compression.
//! Role: Encodes one channel of one four-by-four block.

#global namespace TextureBlocks

using Core, Core.Math

// Subtracting the lower endpoint translates the interpolated entries
// without changing interpolation rounding. Row n holds the n + 1 possible
// offsets in a span of n, with the index in three bits and squared error above.
private func buildBc4Fits(weights: [..] const s32, divisor: s32)->[32896] u16
{
    var result: #returntype
    var slot = 0_u64
    for span in 256
    {
        for value in 0 to span
        {
            var best = Swag.S32.Max
            for weight, index in weights
            {
                let delta = cast(s32, value) - cast(s32, span) * weight / divisor
                let score = ((delta * delta) << 3) | cast(s32, index)
                best = Math.min(best, score)
            }

            result[slot] = cast(u16, best)
            slot         += 1
        }
    }

    return result
}

// The fits of both palettes, made for the first block: the program does not hold these 128 KB.
struct Bc4Fits
{
    whole: [32896] u16
    inner: [32896] u16     // Of the palette that reserves two entries
}

private var g_Bc4Fits: Swag.Once!{Bc4Fits}

func bc4Fits()->*const Bc4Fits
    where result from g_Bc4Fits
{
    return g_Bc4Fits.get(func()->Bc4Fits => {buildBc4Fits([7, 0, 6, 5, 4, 3, 2, 1], 7), buildBc4Fits([0, 5, 1, 2, 3, 4], 5)})
}

private func fitBc4Range(fits: *const Bc4Fits, pixels: [16] u8, high, low: u8)->struct {bits: u64, error: s32}
{
    let span = cast(u32, high) - low
    let row  = span * (span + 1) / 2
    var result: #returntype
    result.bits = cast(u64, high) | (cast(u64, low) << 8)
    for value, texel in pixels
    {
        let fit = fits.whole[row + value - low]
        result.error += cast(s32, fit >> 3)
        result.bits  |= cast(u64, fit & 7) << (16 + 3 * texel)
    }

    return result
}

// The two reserved codes fit 0 and 255 exactly. All other samples lie between
// the inner endpoints and are closer to those than to either reserved code.
private func fitBc4Inner(fits: *const Bc4Fits, pixels: [16] u8, low, high: u8)->struct {bits: u64, error: s32}
{
    let span = cast(u32, high) - low
    let row  = span * (span + 1) / 2
    var result: #returntype
    result.bits = cast(u64, low) | (cast(u64, high) << 8)
    for value, texel in pixels
    {
        let fit = value == 0 ? 6_u16 : value == 255 ? 7_u16 : fits.inner[row + value - low]
        result.error += cast(s32, fit >> 3)
        result.bits  |= cast(u64, fit & 7) << (16 + 3 * texel)
    }

    return result
}

// A byte shuffle can select all sixteen codes at once when the offsets
// fit in four bits. Keep the first code on ties, including repeated entries.
private func narrowCodes()->[16] Simd.U8x16
{
    const Weights: [8] u32 = [7, 0, 6, 5, 4, 3, 2, 1]
    var result: #returntype
    for span in 16_u32
    {
        for value in 0_u32 to span
        {
            var best = Swag.S32.Max
            for weight, index in Weights
            {
                let delta = cast(s32, value) - cast(s32, span * weight / 7)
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

private const Narrow = #run narrowCodes()

// For wider spans the eight entries are distinct. Store the last offset
// below each decision boundary. A tie favors the smaller code, hence
// only the first boundary rounds toward the lower intensity.
private func boundaries()->[256] Simd.U8x16
{
    var result: #returntype
    for span in 16_u32 until 256
    {
        for i in 7_u32
        {
            let left  = span * i / 7
            let right = span * (i + 1) / 7
            result[span][i] = cast(u8, (left + right - (i == 0 ? 0_u32 : 1_u32)) / 2)
        }
    }

    return result
}

private const Limits = #run boundaries()

private func bc4Codes(offsets: Simd.U8x16, span: u8)->Simd.U8x16
{
    if span < 16
    {
        return Simd.shuffle(Narrow[span], offsets)
    }

    const Codes: Simd.U8x16 = [1, 7, 6, 5, 4, 3, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    // Each lane walks the same three levels of the ordered palette,
    // selecting its own threshold by byte shuffle after the first split.
    let limits = Limits[span]
    let half   = (offsets > Simd.splat(limits[3])) & 4
    let pair   = half | ((offsets > Simd.shuffle(limits, half + 1)) & 2)
    let rank   = pair | ((offsets > Simd.shuffle(limits, pair)) & 1)
    return Simd.shuffle(Codes, rank)
}

// Each pair fits in six bits and each row in twelve. Both multiply-add
// stages are exact even with the signed saturation of the byte operation.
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

    // Only the reserved palette needs an error comparison. A span of
    // seven or less already represents every sample exactly.
    let span = high - low
    if span <= 7 or (low != 0 and high != 255)
    {
        let codes = bc4Codes(values - Simd.splat(low), span)
        Slice.storeAt(target, 0, ends | packCodes(codes))
        return
    }

    let pixels = cast([16] u8, values)
    let fits   = bc4Fits()
    var fit    = fitBc4Range(fits, pixels, high, low)
    if fit.error
    {
        // A block of only extremes already fit exactly, so at least one
        // interior sample remains to define the alternate palette.
        let innerLow  = Simd.minimum(values | (values == 0))
        let innerHigh = Simd.maximum(values & (values != 255))
        let alternate = fitBc4Inner(fits, pixels, innerLow, innerHigh)
        if alternate.error < fit.error
        {
            fit = alternate
        }
    }

    Slice.storeAt(target, 0, fit.bits)
}
