//! Format: UASTC LDR 4x4 to ETC2 transcoding.
//! Supported: ETC1 color blocks, valid ETC2 RGB blocks, and EAC alpha blocks for ETC2 RGBA.
//! Role: This file turns one UASTC block into ETC blocks from its texels and its ETC hints.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Ported the hint-driven ETC1 and EAC block encoders.
// @NOTICE: /bin/THIRDPARTY.md#basis-universal
//
// UASTC blocks carry hints chosen by the encoder for ETC: the subblock flip, the differential
// bit, the intensity table of each subblock and a bias on the averaged subblock colors, and for
// alpha modes the EAC table and multiplier. With those, the transcoder averages each subblock,
// applies the bias, and picks each texel's selector by luminance, without searching.
#global namespace Uastc

using Core

// Which modes store each hint. Every mode but the solid one has the first BC1 hint.
const HasBc1Hint1: [19] bool = [true, true, true, true, true, true, true, true, false, true, false, false, false, true, true, true, true, true, true]
const HasEtc1Bias: [19] bool = [true, true, true, true, true, true, true, true, false, true, false, false, false, true, true, true, true, true, true]
const HasAlpha:    [19] bool = [false, false, false, false, false, false, false, false, true, true, true, true, true, true, true, true, true, true, false]

// ETC1 intensity modifiers, from the most negative to the most positive.
const Etc1Intensities: [32] s32 = [
    -8, -2, 2, 8, -17, -5, 5, 17, -29, -9, 9, 29, -42, -13, 13, 42,
    -60, -18, 18, 60, -80, -24, 24, 80, -106, -33, 33, 106, -183, -47, 47, 183]

// ETC1 selector bits of a modifier counted from the brightest: +large, +small, -small, -large.
const Etc1SelectorOfRank: [4] u32 = [1, 0, 2, 3]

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
    flip, differential:   bool
    intensity0, intensity1: u32
    bias:                 u32
    alpha:                u32     // EAC table in the low nibble, multiplier in the high one.
    selector:             u32     // Solid blocks: which selector pattern to store.
    red, green, blue:     u32     // Solid blocks: the stored base color.
}

// Reads the ETC hints of a block checked with [[isValidBlock]].
#[Swag.Safety(.Overflow, false)]
func readEtcHints(block: [*] const u8, mode: u32)->EtcHints
{
    let low  = deref cast(*const u64, block)
    let high = deref cast(*const u64, block + 8)
    var bit  = cast(u32, ModeCodeBits[mode])
    var result: #returntype

    #[Swag.Inline]
    func take(low, high: u64, bit: *u32, count: u32)->u32
    {
        let value = cast(u32, bitsAt(low, high, deref bit, count))
        deref bit += count
        return value
    }

    if mode == SolidMode
    {
        bit += 32
        result.differential = take(low, high, ref bit, 1) != 0
        result.intensity0   = take(low, high, ref bit, 3)
        result.selector     = take(low, high, ref bit, 2)
        result.red          = take(low, high, ref bit, 5)
        result.green        = take(low, high, ref bit, 5)
        result.blue         = take(low, high, ref bit, 5)
        return result
    }

    bit += 1
    if HasBc1Hint1[mode]
    {
        bit += 1
    }

    result.flip         = take(low, high, ref bit, 1) != 0
    result.differential = take(low, high, ref bit, 1) != 0
    result.intensity0   = take(low, high, ref bit, 3)
    result.intensity1   = take(low, high, ref bit, 3)
    if HasEtc1Bias[mode]
    {
        result.bias = take(low, high, ref bit, 5)
    }

    if HasAlpha[mode]
    {
        result.alpha = take(low, high, ref bit, 8)
    }

    return result
}

// Moves a 4- or 5-bit subblock color component by the bias hint, keeping it in `0..limit`.
func applyBias(value: s32, bias, limit, channel, subblock: u32)->s32
{
    var delta = 0_s32
    switch bias
    {
    case 2:  delta = subblock == 0 and channel == 0 ? -1 : 0
    case 5:  delta = subblock == 0 and channel == 1 ? -1 : 0
    case 6:  delta = subblock == 0 and channel == 2 ? -1 : 0
    case 7:  delta = subblock == 0 and channel == 0 ? 1 : 0
    case 11: delta = subblock == 0 and channel == 1 ? 1 : 0
    case 15: delta = subblock == 0 and channel == 2 ? 1 : 0
    case 18: delta = subblock != 0 and channel == 0 ? -1 : 0
    case 19: delta = subblock != 0 and channel == 1 ? -1 : 0
    case 20: delta = subblock != 0 and channel == 2 ? -1 : 0
    case 21: delta = subblock != 0 and channel == 0 ? 1 : 0
    case 24: delta = subblock != 0 and channel == 1 ? 1 : 0
    case 8:  delta = subblock != 0 and channel == 2 ? 1 : 0
    case 10: delta = -2
    case 27: delta = subblock != 0 ? 0 : -1
    case 28: delta = subblock != 0 ? -1 : 1
    case 29: delta = subblock != 0 ? 1 : 0
    case 30: delta = subblock != 0 ? -1 : 0
    case 31: delta = subblock != 0 ? 0 : 1
    default:
        let divisor = channel == 0 ? 1_u32 : (channel == 1 ? 3_u32 : 9_u32)
        delta = cast(s32, (bias / divisor) % 3) - 1
    }

    let top = cast(s32, limit)
    if value == 0
    {
        return delta == -2 ? 3 : delta + 1
    }

    if value == top
    {
        return value + delta - 1
    }

    let moved = value + delta
    if moved < 0 or moved > top
    {
        return value - delta
    }

    return moved
}

// Whether texel (`x`, `y`) lies in the second subblock: the right half, or the bottom one when flipped.
#[Swag.Inline]
func inSecondSubblock(x, y: u32, flip: bool)->bool => flip ? y >= 2 : x >= 2

// Writes the 8-byte ETC1 block of `pixels`, 16 RGBA8 texels row by row, guided by `hints`.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func encodeEtc1(pixels: [*] const u32, mode: u32, hints: EtcHints, target: [*] u8)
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
    target[3] = cast(u8, cast(u32, flip) | (cast(u32, diff) << 1) | (hints.intensity0 << 5) | (hints.intensity1 << 2))

    // Average each subblock at 4 or 5 bits, then apply the encoder's bias.
    var sums: [6] u32
    for i in 16
    {
        let x      = cast(u32, i) & 3
        let y      = cast(u32, i) >> 2
        let offset = inSecondSubblock(x, y, flip) ? 3_u32 : 0
        let texel  = pixels[i]
        sums[offset]     += texel & 255
        sums[offset + 1] += (texel >> 8) & 255
        sums[offset + 2] += (texel >> 16) & 255
    }

    var colors: [6] s32
    for subblock in 2
    {
        for c in 3
        {
            var value = cast(s32, (sums[subblock * 3 + c] * limit + 1020) / (8 * 255))
            if HasEtc1Bias[mode]
            {
                value = applyBias(value, hints.bias, limit, c, subblock)
            }

            colors[subblock * 3 + c] = value
        }
    }

    // The base colors as stored, and as each subblock decodes them.
    var bases: [6] s32
    for c in 3
    {
        if diff
        {
            let delta = Math.clamp(colors[3 + c] - colors[c], -4, 3)
            target[c] = cast(u8, (colors[c] << 3) | (delta & 7))
            let second = colors[c] + delta
            bases[c]     = (colors[c] << 3) | (colors[c] >> 2)
            bases[3 + c] = (second << 3) | (second >> 2)
        }
        else
        {
            target[c] = cast(u8, colors[3 + c] | (colors[c] << 4))
            bases[c]     = colors[c] * 17
            bases[3 + c] = colors[3 + c] * 17
        }
    }

    // Each texel takes the modifier its luminance falls closest to, by the midpoints between the
    // luminances of the subblock's four colors.
    var thresholds: [6] u32
    for subblock in 2
    {
        let table = (subblock == 0 ? hints.intensity0 : hints.intensity1) * 4
        var luma: [4] u32
        for i in 4
        {
            let modifier = Etc1Intensities[table + i]
            let red      = cast(u32, Math.clamp(bases[subblock * 3] + modifier, 0, 255))
            let green    = cast(u32, Math.clamp(bases[subblock * 3 + 1] + modifier, 0, 255))
            let blue     = cast(u32, Math.clamp(bases[subblock * 3 + 2] + modifier, 0, 255))
            luma[i] = red * 54 + green * 183 + blue * 19
        }

        thresholds[subblock * 3]     = luma[0] + luma[1]
        thresholds[subblock * 3 + 1] = luma[1] + luma[2]
        thresholds[subblock * 3 + 2] = luma[2] + luma[3]
    }

    var lsb, msb: u32
    for i in 16
    {
        let x      = cast(u32, i) & 3
        let y      = cast(u32, i) >> 2
        let first  = inSecondSubblock(x, y, flip) ? 3_u32 : 0
        let texel  = pixels[i]
        let luma   = (texel & 255) * 108 + ((texel >> 8) & 255) * 366 + ((texel >> 16) & 255) * 38
        let rank   = cast(u32, luma < thresholds[first]) + cast(u32, luma < thresholds[first + 1]) + cast(u32, luma < thresholds[first + 2])
        let index  = Etc1SelectorOfRank[rank]
        let bit    = x * 4 + y
        lsb |= (index & 1) << bit
        msb |= (index >> 1) << bit
    }

    target[4] = cast(u8, msb >> 8)
    target[5] = cast(u8, msb & 255)
    target[6] = cast(u8, lsb >> 8)
    target[7] = cast(u8, lsb & 255)
}

// Writes the 8-byte EAC alpha block of `pixels`, guided by the EAC hint of `hints`.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func encodeEacAlpha(pixels: [*] const u32, mode: u32, color: u32, hints: EtcHints, target: [*] u8)
{
    // A block whose alpha is constant: table 13 with multiplier 1 has a zero modifier.
    func flat(target: [*] u8, alpha: u32)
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

    var lowest  = 255_u32
    var highest = 0_u32
    for i in 16
    {
        let alpha = pixels[i] >> 24
        lowest  = Math.min(lowest, alpha)
        highest = Math.max(highest, alpha)
    }

    if lowest == highest
    {
        flat(target, lowest)
        return
    }

    let table      = hints.alpha & 15
    let multiplier = Math.max(1_u32, hints.alpha >> 4)
    let modifiers  = EacModifiers.buffer + table * 8

    // The base sits where the table's zero lands between the extremes. This repeats the
    // reference's single-precision arithmetic, each operation rounded once.
    let span     = cast(f32, modifiers[7] - modifiers[3])
    let fraction = cast(f32, -modifiers[3]) / span
    let scaled   = cast(f32, cast(f64, cast(f32, highest - lowest)) * cast(f64, fraction))
    let center   = cast(s32, Math.round(cast(f32, cast(f64, cast(f32, lowest)) + cast(f64, scaled))))
    target[0] = cast(u8, center)
    target[1] = cast(u8, (multiplier << 4) | table)

    var values: [8] s32
    for j in 8
    {
        values[j] = Math.clamp(center + modifiers[j] * cast(s32, multiplier), 0, 255)
    }

    var selectors = 0_u64
    for i in 16
    {
        // Column by column: texel `i` is at row `i & 3` and column `i >> 2`.
        let alpha = cast(s32, pixels[(i & 3) * 4 + (i >> 2)] >> 24)
        var best  = Swag.U32.Max
        for j in 8
        {
            best = Math.min(best, (cast(u32, Math.abs(values[j] - alpha)) << 3) | cast(u32, j))
        }

        selectors |= cast(u64, best & 7) << (45 - i * 3)
    }

    for i in 6
    {
        target[2 + i] = cast #wrap(u8, selectors >> (40 - i * 8))
    }
}

// Transcodes one UASTC block, checked with [[isValidBlock]], to ETC2: an 8-byte ETC1 color block,
// or with `withAlpha` a 16-byte block of EAC alpha followed by that color block.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func transcodeEtc2(source: [*] const u8, target: [*] u8, withAlpha: bool)
{
    var pixels: [16] u32
    decodeBlock(source, ref pixels)
    let mode  = cast(u32, HuffModes[source[0] & 127])
    let hints = readEtcHints(source, mode)
    let color = pixels[0]
    if withAlpha
    {
        encodeEacAlpha(pixels.buffer, mode, color, hints, target)
        encodeEtc1(pixels.buffer, mode, hints, target + 8)
        return
    }

    encodeEtc1(pixels.buffer, mode, hints, target)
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
    let target = result.storage()
    for block in count
    {
        let blockSource = source.buffer + block * BlockBytes
        if not isValidBlock(blockSource)
        {
            fail InvalidFormatError{"UASTC block has an undefined mode or partition pattern"}
        }

        transcodeEtc2(blockSource, target + block * size, withAlpha)
    }

    return result
}
