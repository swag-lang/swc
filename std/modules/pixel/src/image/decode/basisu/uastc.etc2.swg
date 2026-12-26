//! Format: UASTC LDR 4x4 to ETC2 transcoding.
//! Supported: ETC1 color blocks, valid ETC2 RGB blocks, and EAC alpha blocks for ETC2 RGBA.
//! Role: This file turns one UASTC block into ETC blocks from its texels and its ETC hints.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Ported the hint-driven ETC1 and EAC block encoders.
// @NOTICE: /THIRDPARTY.md#basis-universal
//
// UASTC blocks carry hints chosen by the encoder for ETC: the subblock flip, the differential
// bit, the intensity table of each subblock and a bias on the averaged subblock colors, and for
// alpha modes the EAC table and multiplier. With those, the transcoder averages each subblock,
// applies the bias, and picks each texel's selector by luminance, without searching.
#global #[Swag.StrictSafety]
#global namespace Uastc

using Core, Core.Errors, Core.Math, Pixel.Jp2Tier1

// Which modes store each hint. Every mode but the solid one has the first BC1 hint.
const HasBc1Hint1: [19] bool = [true, true, true, true, true, true, true, true, false, true, false, false, false, true, true, true, true, true, true]
const HasEtc1Bias: [19] bool = [true, true, true, true, true, true, true, true, false, true, false, false, false, true, true, true, true, true, true]
const HasAlpha:    [19] bool = [false, false, false, false, false, false, false, false, true, true, true, true, true, true, true, true, true, true, false]

// ETC1 intensity modifiers, from the most negative to the most positive.
const Etc1Intensities: [32] s16 = [
    -8, -2, 2, 8, -17, -5, 5, 17, -29, -9, 9, 29, -42, -13, 13, 42,
    -60, -18, 18, 60, -80, -24, 24, 80, -106, -33, 33, 106, -183, -47, 47, 183]

// Selector bytes of a solid block for each of its four selector hints.
const SolidEtc1Selectors: [4] u32 = [0xFFFF_FFFF, 0x0000_FFFF, 0, 0xFFFF_0000]

// EAC modifiers of each table, and the selector bytes that point every texel at modifier 4.
const EacModifiers: [128] s32 = [
    -3, -6, -9, -15, 2, 5, 8, 14, -3, -7, -10, -13, 2, 6, 9, 12, -2, -5, -8, -13, 1, 4, 7, 12, -2, -4, -6, -13, 1, 3, 5, 12,
    -3, -6, -8, -12, 2, 5, 7, 11, -3, -7, -9, -11, 2, 6, 8, 10, -4, -7, -8, -11, 3, 6, 7, 10, -3, -5, -8, -11, 2, 4, 7, 10,
    -2, -6, -8, -10, 1, 5, 7, 9, -2, -5, -8, -10, 1, 4, 7, 9, -2, -4, -8, -10, 1, 3, 7, 9, -2, -5, -7, -10, 1, 4, 6, 9,
    -3, -4, -7, -10, 2, 3, 6, 9, -1, -2, -3, -10, 0, 1, 2, 9, -4, -6, -8, -9, 3, 5, 7, 8, -3, -5, -7, -9, 2, 4, 6, 8]
const EacFlatSelectors: [6] u8 = [0x92, 0x49, 0x24, 0x92, 0x49, 0x24]

// The ETC hints of one block.
struct EtcHints
{
    flip, differential:     bool
    intensity0, intensity1: u32
    bias:                   u32
    alpha:                  u32     // EAC table in the low nibble, multiplier in the high one.
    selector:               u32     // Solid blocks: which selector pattern to store.
    red, green, blue:       u32     // Solid blocks: the stored base color.
}

// Reads the ETC hints of a block checked with [[isValidBlock]]. They all lie in its first 64 bits.
#[Swag.Inline]
func readEtcHints(block: [..] const u8, mode: u32)->EtcHints
{
    let low = Slice.loadAt!{u64}(block, 0)
    var result: #returntype
    if mode == SolidMode
    {
        // The hints follow the 32-bit color.
        let hints = cast(u32, low >> (ModeCodeBits[mode] + 32))
        result.differential = (hints & 1) != 0
        result.intensity0   = (hints >> 1) & 7
        result.selector     = (hints >> 4) & 3
        result.red          = (hints >> 6) & 31
        result.green        = (hints >> 11) & 31
        result.blue         = (hints >> 16) & 31
        return result
    }

    // The hints follow one or two BC1 hint bits.
    let hints = cast(u32, low >> (ModeCodeBits[mode] + 1 + cast(u32, HasBc1Hint1[mode])))
    result.flip         = (hints & 1) != 0
    result.differential = ((hints >> 1) & 1) != 0
    result.intensity0   = (hints >> 2) & 7
    result.intensity1   = (hints >> 5) & 7
    var next = 8_u32
    if HasEtc1Bias[mode]
    {
        result.bias = (hints >> 8) & 31
        next        = 13
    }

    if HasAlpha[mode]
    {
        result.alpha = (hints >> next) & 255
    }

    return result
}

// Returns the change the bias hint `bias` makes to one channel of one subblock.
func biasDelta(bias, channel, subblock: u32)->s32
{
    switch bias
    {
    case 2:
        return subblock == 0 and channel == 0 ? -1 : 0

    case 5:
        return subblock == 0 and channel == 1 ? -1 : 0

    case 6:
        return subblock == 0 and channel == 2 ? -1 : 0

    case 7:
        return subblock == 0 and channel == 0 ? 1 : 0

    case 11:
        return subblock == 0 and channel == 1 ? 1 : 0

    case 15:
        return subblock == 0 and channel == 2 ? 1 : 0

    case 18:
        return subblock != 0 and channel == 0 ? -1 : 0

    case 19:
        return subblock != 0 and channel == 1 ? -1 : 0

    case 20:
        return subblock != 0 and channel == 2 ? -1 : 0

    case 21:
        return subblock != 0 and channel == 0 ? 1 : 0

    case 24:
        return subblock != 0 and channel == 1 ? 1 : 0

    case 8:
        return subblock != 0 and channel == 2 ? 1 : 0

    case 10:
        return -2

    case 27:
        return subblock != 0 ? 0 : -1

    case 28:
        return subblock != 0 ? -1 : 1

    case 29:
        return subblock != 0 ? 1 : 0

    case 30:
        return subblock != 0 ? -1 : 0

    case 31:
        return subblock != 0 ? 0 : 1

    default:
        let divisor = channel == 0 ? 1_u32 : (channel == 1 ? 3_u32 : 9_u32)
        return cast(s32, (bias / divisor) % 3) - 1
    }
}

// Returns the [[biasDelta]] of every bias hint, subblock and channel, at
// `(bias * 2 + subblock) * 4 + channel`, with a zero fourth lane.
func biasDeltas()->[256] s32
{
    var result: [256] s32
    for bias in 32
    {
        for subblock in 2
        {
            for channel in 3
            {
                result[(bias * 2 + subblock) * 4 + channel] = biasDelta(bias, channel, subblock)
            }
        }
    }

    return result
}

const Etc1BiasDeltas: [256] s32 = #run
{
    return biasDeltas()
}

// Moves the 4- or 5-bit subblock color components of `value` by `delta`, from
// [[Etc1BiasDeltas]], keeping each in `0..top`.
#[Swag.Inline]
func applyBias(value, delta, top: Simd.S32x4)->Simd.S32x4
{
    const Zero     = Simd.splat(0_s32)
    const One      = Simd.splat(1_s32)
    const MinusTwo = Simd.splat(-2_s32)
    const Three    = Simd.splat(3_s32)

    // A component at either end moves inward; inside, a move that would leave the range
    // goes the other way.
    let moved   = value + delta
    let outside = (moved < Zero) | (moved > top)
    var result  = Simd.select(outside, value - delta, moved)
    result = Simd.select(value == top, moved - One, result)
    return Simd.select(value == Zero, Simd.select(delta == MinusTwo, Three, delta + One), result)
}

// Returns the midpoints between the luminances of the four colors of each subblock, those of
// the first subblock in the low lanes. `bases` holds the decoded base color of each subblock,
// red, green and blue in lanes 0..2 and 4..6, and `modifiers` the four modifiers of each one.
#[Swag.Inline]
func subblockThresholds(bases, modifiers: Simd.S16x8)->[2] Simd.S32x4
{
    const Zero  = Simd.splat(0_s16)
    const Limit = Simd.splat(255_s16)
    let red   = Math.clamp(Simd.permute(bases, cast(Simd.U16x8, [0_u16, 0, 0, 0, 4, 4, 4, 4])) + modifiers, Zero, Limit)
    let green = Math.clamp(Simd.permute(bases, cast(Simd.U16x8, [1_u16, 1, 1, 1, 5, 5, 5, 5])) + modifiers, Zero, Limit)
    let blue  = Math.clamp(Simd.permute(bases, cast(Simd.U16x8, [2_u16, 2, 2, 2, 6, 6, 6, 6])) + modifiers, Zero, Limit)

    // A luminance is at most 255 * 256, which fits 16-bit lanes; the midpoints need 32 bits.
    const Next = cast(Simd.U32x4, [1_u32, 2, 3, 3])
    let luma = cast #bit(Simd.U16x8, red) * 54_u16 +
               cast #bit(Simd.U16x8, green) * 183_u16 +
               cast #bit(Simd.U16x8, blue) * 19_u16
    let first  = cast #bit(Simd.S32x4, Simd.widenLow(luma))
    let second = cast #bit(Simd.S32x4, Simd.widenHigh(luma))
    return [first + Simd.permute(first, Next), second + Simd.permute(second, Next)]
}

// Byte order that turns 16 texel bytes stored row by row into column by column.
const ColumnOrder = cast(Simd.U8x16, [0_u8, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15])

// Returns one bit per texel of the four row masks, texel (`x`, `y`) at bit `x * 4 + y`, as ETC1
// orders its selectors.
#[Swag.Inline]
func columnBits(row0, row1, row2, row3: Simd.U32x4)->u32
{
    let top    = Simd.packSigned(cast #bit(Simd.S32x4, row0), cast #bit(Simd.S32x4, row1))
    let bottom = Simd.packSigned(cast #bit(Simd.S32x4, row2), cast #bit(Simd.S32x4, row3))
    let bytes  = cast #bit(Simd.U8x16, Simd.packSigned(top, bottom))
    return Simd.bitmask(Simd.shuffle(bytes, ColumnOrder))
}

// Returns twice the luminance of each RGBA8 texel of a row, at the scale of the ETC1 thresholds,
// from its `left` and `right` texel pairs widened to 16-bit lanes.
#[Swag.Inline]
func rowLuma(left, right: Simd.U16x8)->Simd.S32x4
{
    const Weights = cast(Simd.S16x8, [108_s16, 366, 38, 0, 108, 366, 38, 0])
    let first  = cast #bit(Simd.U32x4, Simd.mulAddPairs(cast #bit(Simd.S16x8, left), Weights))
    let second = cast #bit(Simd.U32x4, Simd.mulAddPairs(cast #bit(Simd.S16x8, right), Weights))
    return cast #bit(Simd.S32x4, Simd.deinterleaveEven(first, second) + Simd.deinterleaveOdd(first, second))
}

// Writes the 8-byte ETC1 block of `pixels`, 16 RGBA8 texels row by row, guided by `hints`.
#[Swag.Safety(.Overflow, false)]
func encodeEtc1(pixels: *const ([16] u32), mode: u32, hints: EtcHints, target: [..] u8)
{
    if mode == SolidMode
    {
        let intensity = hints.intensity0
        target[3] = cast(u8, (cast(u32, hints.differential) << 1) | (intensity << 5) | (intensity << 2))
        let channels: [3] u32 = [hints.red, hints.green, hints.blue]
        for c in 3
        {
            let value = channels[c]
            target[c] = cast #wrap(u8, hints.differential ? value << 3 : value | (value << 4))
        }

        let selectors = SolidEtc1Selectors[hints.selector]
        for i in 4
        {
            target[4 + i] = cast #wrap(u8, selectors >> (i * 8))
        }

        return
    }

    let flip  = hints.flip
    let diff  = hints.differential
    let limit = diff ? 31_u32 : 15_u32

    // Sum each subblock: every row widens its left and right texel pairs to 16-bit lanes, and a
    // subblock gathers the left or right pairs of all rows, or both pairs of its two rows.
    let row0   = Slice.loadAt!{Simd.U32x4}(deref pixels, 0)
    let row1   = Slice.loadAt!{Simd.U32x4}(deref pixels, 4)
    let row2   = Slice.loadAt!{Simd.U32x4}(deref pixels, 8)
    let row3   = Slice.loadAt!{Simd.U32x4}(deref pixels, 12)
    let left0  = Simd.widenLow(cast #bit(Simd.U8x16, row0))
    let left1  = Simd.widenLow(cast #bit(Simd.U8x16, row1))
    let left2  = Simd.widenLow(cast #bit(Simd.U8x16, row2))
    let left3  = Simd.widenLow(cast #bit(Simd.U8x16, row3))
    let right0 = Simd.widenHigh(cast #bit(Simd.U8x16, row0))
    let right1 = Simd.widenHigh(cast #bit(Simd.U8x16, row1))
    let right2 = Simd.widenHigh(cast #bit(Simd.U8x16, row2))
    let right3 = Simd.widenHigh(cast #bit(Simd.U8x16, row3))
    var first  = left0 + left1 + left2 + left3
    var second = right0 + right1 + right2 + right3
    if flip
    {
        first  = left0 + right0 + left1 + right1
        second = left2 + right2 + left3 + right3
    }

    // Add the two texels of each pair: the first subblock lands in lanes 0..3, the second in 4..7,
    // red first.
    let firstHalves  = cast #bit(Simd.U64x2, first)
    let secondHalves = cast #bit(Simd.U64x2, second)
    let sums         = cast #bit(Simd.U16x8, Simd.interleaveLow(firstHalves, secondHalves)) +
                       cast #bit(Simd.U16x8, Simd.interleaveHigh(firstHalves, secondHalves))

    // Average each subblock at 4 or 5 bits, `(sum * limit + 1020) / (8 * 255)`, then apply the
    // encoder's bias. Every step fits 16-bit lanes: the division is by 8, then by 255 through
    // an exact reciprocal.
    let top      = Simd.splat(cast(s32, limit))
    let quotient = (sums * cast(u16, limit) + 1020_u16) >> 3
    let averages = Simd.mulHigh(quotient, Simd.splat(32897_u16)) >> 7
    var colors0  = cast #bit(Simd.S32x4, Simd.widenLow(averages))
    var colors1  = cast #bit(Simd.S32x4, Simd.widenHigh(averages))
    if HasEtc1Bias[mode]
    {
        let deltas = Etc1BiasDeltas[hints.bias * 8 until (hints.bias + 1) * 8]
        colors0 = applyBias(colors0, Slice.loadAt!{Simd.S32x4}(deltas, 0), top)
        colors1 = applyBias(colors1, Slice.loadAt!{Simd.S32x4}(deltas, 4), top)
    }

    // The base colors as stored, and as each subblock decodes them.
    var stored, base0, base1: Simd.S32x4
    if diff
    {
        let delta  = Math.clamp(colors1 - colors0, Simd.splat(-4_s32), Simd.splat(3_s32))
        let second = colors0 + delta
        stored = (colors0 << 3) | (delta & Simd.splat(7_s32))
        base0  = (colors0 << 3) | (colors0 >> 2)
        base1  = (second << 3) | (second >> 2)
    }
    else
    {
        stored = colors1 | (colors0 << 4)
        base0  = colors0 * Simd.splat(17_s32)
        base1  = colors1 * Simd.splat(17_s32)
    }

    let storedWords = cast #bit(Simd.S16x8, Simd.packUnsigned(stored, stored))
    Slice.storeAt(target, 0, cast #bit(Simd.U32x4, Simd.packUnsigned(storedWords, storedWords))[0])
    target[3] = cast(u8, cast(u32, flip) | (cast(u32, diff) << 1) | (hints.intensity0 << 5) | (hints.intensity1 << 2))

    // Each texel takes the modifier its luminance falls closest to, by the midpoints between the
    // luminances of the subblock's four colors.
    let modifiers0  = Slice.loadAt!{u64}(Etc1Intensities, hints.intensity0 * 4)
    let modifiers1  = Slice.loadAt!{u64}(Etc1Intensities, hints.intensity1 * 4)
    let modifiers   = cast #bit(Simd.S16x8, cast(Simd.U64x2, [modifiers0, modifiers1]))
    let thresholds  = subblockThresholds(Simd.packSigned(base0, base1), modifiers)
    let thresholds0 = thresholds[0]
    let thresholds1 = thresholds[1]

    // The midpoints of the rows of each half: a row is split between the subblocks, or lies
    // whole in one of them when flipped.
    var top0    = Simd.permute2(thresholds0, thresholds1, cast(Simd.U32x4, [0_u32, 0, 4, 4]))
    var top1    = Simd.permute2(thresholds0, thresholds1, cast(Simd.U32x4, [1_u32, 1, 5, 5]))
    var top2    = Simd.permute2(thresholds0, thresholds1, cast(Simd.U32x4, [2_u32, 2, 6, 6]))
    var bottom0 = top0
    var bottom1 = top1
    var bottom2 = top2
    if flip
    {
        top0    = Simd.permute(thresholds0, cast(Simd.U32x4, [0_u32, 0, 0, 0]))
        top1    = Simd.permute(thresholds0, cast(Simd.U32x4, [1_u32, 1, 1, 1]))
        top2    = Simd.permute(thresholds0, cast(Simd.U32x4, [2_u32, 2, 2, 2]))
        bottom0 = Simd.permute(thresholds1, cast(Simd.U32x4, [0_u32, 0, 0, 0]))
        bottom1 = Simd.permute(thresholds1, cast(Simd.U32x4, [1_u32, 1, 1, 1]))
        bottom2 = Simd.permute(thresholds1, cast(Simd.U32x4, [2_u32, 2, 2, 2]))
    }

    // The midpoints increase with the modifiers, so the rank of a texel, the number of midpoints
    // above its luminance, is told by three comparisons: rank 2 or 3 below the middle one, rank 3
    // below the lowest and rank 0 at or above the highest. Selectors 1, 0, 2 and 3 by rank have
    // their high bit at ranks 2 and 3, and their low bit at ranks 0 and 3.
    let luma0 = rowLuma(left0, right0)
    let luma1 = rowLuma(left1, right1)
    let luma2 = rowLuma(left2, right2)
    let luma3 = rowLuma(left3, right3)
    let msb   = columnBits(luma0 < top1, luma1 < top1, luma2 < bottom1, luma3 < bottom1)
    let lsb   = columnBits((luma0 < top0) | (luma0 >= top2),
                           (luma1 < top0) | (luma1 >= top2),
                           (luma2 < bottom0) | (luma2 >= bottom2),
                           (luma3 < bottom0) | (luma3 >= bottom2))

    target[4] = cast(u8, msb >> 8)
    target[5] = cast(u8, msb & 255)
    target[6] = cast(u8, lsb >> 8)
    target[7] = cast(u8, lsb & 255)
}

// Weights that merge selector bytes in pairs, then pairs into groups of four, the first one highest.
const EacPairWeights = cast(Simd.S8x16, [8_s8, 1, 8, 1, 8, 1, 8, 1, 8, 1, 8, 1, 8, 1, 8, 1])
const EacQuadWeights = cast(Simd.S16x8, [64_s16, 1, 64, 1, 64, 1, 64, 1])

// Writes the 8-byte EAC alpha block of `pixels`, guided by the EAC hint of `hints`.
#[Swag.Safety(.Overflow, false)]
func encodeEacAlpha(pixels: *const ([16] u32), mode: u32, color: u32, hints: EtcHints, target: [..] u8)
{
    // A block whose alpha is constant: table 13 with multiplier 1 has a zero modifier.
    func flat(target: [..] u8, alpha: u32)
    {
        target[0] = cast(u8, alpha)
        target[1] = (1 << 4) | 13
        for i in 6
        {
            target[2 + i] = EacFlatSelectors[i]
        }
    }

    if not HasAlpha[mode] or mode == SolidMode
    {
        flat(target, mode == SolidMode ? color >> 24 : 255)
        return
    }

    // The alphas column by column: texel `i` is at row `i & 3` and column `i >> 2`.
    let alpha0 = cast #bit(Simd.S32x4, Slice.loadAt!{Simd.U32x4}(deref pixels, 0) >> 24)
    let alpha1 = cast #bit(Simd.S32x4, Slice.loadAt!{Simd.U32x4}(deref pixels, 4) >> 24)
    let alpha2 = cast #bit(Simd.S32x4, Slice.loadAt!{Simd.U32x4}(deref pixels, 8) >> 24)
    let alpha3 = cast #bit(Simd.S32x4, Slice.loadAt!{Simd.U32x4}(deref pixels, 12) >> 24)
    let rows   = Simd.packUnsigned(Simd.packSigned(alpha0, alpha1), Simd.packSigned(alpha2, alpha3))
    let alphas = Simd.shuffle(rows, ColumnOrder)

    let lowest  = cast(u32, Simd.minimum(alphas))
    let highest = cast(u32, Simd.maximum(alphas))
    if lowest == highest
    {
        flat(target, lowest)
        return
    }

    let table      = hints.alpha & 15
    let multiplier = Math.max(1_u32, hints.alpha >> 4)
    let modifiers  = EacModifiers[table * 8 until (table + 1) * 8]

    // The base sits where the table's zero lands between the extremes. This repeats the
    // reference's single-precision arithmetic, each operation rounded once.
    let span     = cast(f32, modifiers[7] - modifiers[3])
    let fraction = cast(f32, -modifiers[3]) / span
    let scaled   = cast(f32, cast(f64, cast(f32, highest - lowest)) * cast(f64, fraction))
    let center   = cast(s32, Math.round(cast(f32, cast(f64, cast(f32, lowest)) + cast(f64, scaled))))
    target[0] = cast(u8, center)
    target[1] = cast(u8, (multiplier << 4) | table)

    // Each texel takes the nearest of the eight values, the lowest index on a tie: the distance
    // and the index share one key, eight texels to a vector.
    let first      = cast #bit(Simd.S16x8, Simd.widenLow(alphas))
    let second     = cast #bit(Simd.S16x8, Simd.widenHigh(alphas))
    var bestFirst  = Simd.splat(Swag.S16.Max)
    var bestSecond = Simd.splat(Swag.S16.Max)
    for j in 8
    {
        let value = Simd.splat(cast(s16, Math.clamp(center + modifiers[j] * cast(s32, multiplier), 0, 255)))
        let index = Simd.splat(cast(s16, j))
        bestFirst  = Math.min(bestFirst, (Math.abs(first - value) << 3) | index)
        bestSecond = Math.min(bestSecond, (Math.abs(second - value) << 3) | index)
    }

    // Three selector bits per texel, the first texel highest: pairs of 6 bits, then groups of 12.
    let indices   = Simd.packUnsigned(bestFirst & 7_s16, bestSecond & 7_s16)
    let groups    = Simd.mulAddPairs(Simd.mulAddPairs(indices, EacPairWeights), EacQuadWeights)
    let selectors = (cast(u64, groups[0]) << 36) |
                    (cast(u64, groups[1]) << 24) |
                    (cast(u64, groups[2]) << 12) |
                    cast(u64, groups[3])
    for i in 6
    {
        target[2 + i] = cast #wrap(u8, selectors >> (40 - i * 8))
    }
}

// Transcodes one UASTC block, checked with [[isValidBlock]], to ETC2: an 8-byte ETC1 color block,
// or with `withAlpha` a 16-byte block of EAC alpha followed by that color block.
#[Swag.Safety(.Overflow, false)]
func transcodeEtc2(source: [..] const u8, target: [..] u8, withAlpha: bool)
{
    var pixels: [16] u32
    decodeBlock(source, ref pixels)
    let mode  = cast(u32, HuffModes[source[0] & 127])
    let hints = readEtcHints(source, mode)
    let color = pixels[0]
    if withAlpha
    {
        encodeEacAlpha(ref pixels, mode, color, hints, target)
        encodeEtc1(ref pixels, mode, hints, target[8 to])
        return
    }

    encodeEtc1(ref pixels, mode, hints, target)
}

// Transcodes `count` UASTC blocks of `source` to as many ETC2 RGB blocks, or with `withAlpha` ETC2 RGBA blocks.
func transcodeBlocksEtc2(source: [..] const u8, count: u64, withAlpha: bool)->Array!{u8} fail
{
    if count > source.count / BlockBytes
    {
        fail InvalidFormatError{"UASTC texture data is truncated"}
    }

    let size = withAlpha ? 16_u64 : 8
    var result: #returntype
    result.resize(count * size)
    let target = result.toSlice()
    for block in count
    {
        let blockSource = source[block * BlockBytes until (block + 1) * BlockBytes]
        if not isValidBlock(blockSource)
        {
            fail InvalidFormatError{"UASTC block has an undefined mode or partition pattern"}
        }

        transcodeEtc2(blockSource, target[block * size until (block + 1) * size], withAlpha)
    }

    return result
}
