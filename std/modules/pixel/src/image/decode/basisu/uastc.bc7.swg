//! Format: UASTC LDR 4x4 to BC7 transcoding.
//! Supported: Every one of the 19 UASTC modes, each written as the BC7 mode the reference
//!            transcoder picks for it.
//! Role: This file turns one unpacked UASTC block directly into BC7 block bytes.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Ported the UASTC to BC7 conversion and the BC7 block packing.
// @NOTICE: /THIRDPARTY.md#basis-universal
//
// UASTC was designed so that each mode maps onto one BC7 mode: the weights keep their values and
// only the endpoints are requantized, with the BC7 p-bits that land closest to the ASTC endpoints.
// The partition patterns UASTC allows are those that BC7 shares, possibly with the subsets swapped
// or, for mode 7, a two-subset pattern written as a three-subset BC7 pattern.
#global namespace Uastc

using Core, Core.Errors

// BC7 pattern of each two-subset UASTC pattern, and whether its subsets are swapped.
const Bc7Patterns2Ids: [30] u8   = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 29, 32, 33, 52]
const Bc7Invert2:      [30] bool = [
    false, false, true, false, true, false, true, true, false, true, false, true, true, true, false,
    true, true, true, false, false, false, true, true, false, true, false, true, true, true, true]

// BC7 pattern of each three-subset UASTC pattern, and the permutation of its subsets.
const Bc7Patterns3Ids:  [11] u8 = [4, 8, 9, 10, 11, 12, 13, 20, 35, 36, 57]
const Bc7Patterns3Perm: [11] u8 = [0, 5, 5, 2, 2, 0, 4, 1, 1, 5, 0]
const Bc7SubsetPerms:   [18] u8 = [0, 1, 2, 1, 2, 0, 2, 0, 1, 2, 1, 0, 0, 2, 1, 1, 0, 2]

// BC7 three-subset pattern of each mode 7 pattern, and how its subsets fold onto two.
const Bc7Patterns7Ids:  [19] u8 = [10, 11, 0, 2, 8, 13, 1, 33, 40, 20, 21, 58, 3, 32, 59, 34, 20, 14, 31]
const Bc7Patterns7Fold: [19] u8 = [4, 4, 3, 4, 5, 4, 2, 2, 3, 4, 0, 3, 0, 2, 1, 3, 1, 4, 3]

// Index precision, endpoint precision and p-bits of the BC7 modes the transcoder writes.
const Bc7Subsets:     [8] u8   = [3, 2, 3, 2, 1, 1, 1, 2]
const Bc7ColorIndex:  [8] u8   = [3, 3, 2, 2, 2, 2, 4, 2]
const Bc7ColorBits:   [8] u8   = [4, 6, 5, 7, 5, 7, 7, 5]
const Bc7AlphaBits:   [8] u8   = [0, 0, 0, 0, 6, 8, 7, 5]
const Bc7HasPBits:    [8] bool = [true, true, false, true, false, false, true, true]
const Bc7SharedPBits: [8] bool = [false, true, false, false, false, false, false, false]

// Conversion of 5-bit weights to the 4-bit indices of BC7 mode 6. 2-bit weights scale by 5 and
// 3-bit weights `w` become `2w`, plus one from 4 up: 0, 2, 4, 6, 9, 11, 13, 15.
const Index4From5: [32] u8 = [0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 6, 7, 8, 9, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15]

// Index of a solid color in BC7 modes 5 and 6, and its interpolation weight out of 64.
const SolidIndex5 = 1_u8
const SolidIndex6 = 5_u8
const SolidWeight = 21_u32

// The 7-bit endpoints whose interpolation at the solid index lands closest to an 8-bit value.
struct SolidEndpoints
{
    low, high: u8
    error:     u16
}

// For each value: the endpoints of mode 5, whose 7-bit endpoints replicate their top bit.
const Solid5: [256] SolidEndpoints = #run
{
    return solidEndpoints(2)
}

// For each value and p-bit: the endpoints of mode 6, whose 7-bit endpoints share the p-bit.
const Solid6Low: [256] SolidEndpoints = #run
{
    return solidEndpoints(0)
}

const Solid6High: [256] SolidEndpoints = #run
{
    return solidEndpoints(1)
}

// Returns the best endpoint pair of each value for a p-bit `parity`, or 2 for top-bit replication.
//
// This is the exhaustive search of the reference transcoder: the first pair in (low, high) order
// with the least squared error. Only the first pair reaching each interpolated value can win.
func solidEndpoints(parity: u32)->[256] SolidEndpoints
{
    var firstOrder: [256] u32
    var firstPair:  [256] u16
    for i in 256
    {
        firstOrder[i] = Swag.U32.Max
    }

    for low in 128
    {
        for high in 128
        {
            let lowValue  = parity == 2 ? (low << 1) | (low >> 6) : (low << 1) | parity
            let highValue = parity == 2 ? (high << 1) | (high >> 6) : (high << 1) | parity
            let value     = (lowValue * (64 - SolidWeight) + highValue * SolidWeight + 32) >> 6
            let order     = low * 128 + high
            if order < firstOrder[value]
            {
                firstOrder[value] = order
                firstPair[value]  = cast(u16, order)
            }
        }
    }

    var result: [256] SolidEndpoints
    for value in 256
    {
        for distance in 256
        {
            var best = Swag.U32.Max
            if value >= distance
            {
                best = firstOrder[value - distance]
            }

            if value + distance < 256
            {
                best = Swag.min(best, firstOrder[value + distance])
            }

            if best != Swag.U32.Max
            {
                result[value] = {cast(u8, best >> 7), cast(u8, best & 127), cast(u16, distance * distance)}
                break
            }
        }
    }

    return result
}

// A BC7 block before packing: endpoints at their mode's precision, subset by subset.
struct Bc7Block
{
    mode:         u32
    partition:    u32
    rotation:     u32
    low:          [12] u8     // Four components per subset.
    high:         [12] u8
    pbits:        [6] u8     // Low and high p-bit per subset.
    colorIndices: u64        // Index of each texel at the mode's precision, the first one lowest.
    alphaIndices: u64
}

// The endpoints of one subset as 8-bit values, red, green, blue and alpha. Two components are
// luminance and alpha; an opaque block has an alpha of 255.
struct SubsetEndpoints
{
    low, high: [4] u8
}

// Each 8-bit value as the fraction the reference p-bit search starts from.
const Fractions: [256] f32 = #run
{
    var result: [256] f32
    for value in 256
    {
        result[value] = cast(f32, value) / 255.0_f32
    }

    return result
}

// The endpoint the p-bit search picks for an 8-bit value under each p-bit: its code without the
// p-bit, that code widened back to 8 bits, and the squared error of the unique p-bit search.
//
// That error is the widened code less the value scaled back to 8 bits, rounded once to f32 as
// a fused multiply-add rounds it, then squared exactly in f64.
struct PBitCode
{
    squares:  [2] f64
    endpoint: [2] u8
    expanded: [2] u8
}

const PBitCodes5: [256] PBitCode = #run
{
    return pbitCodes(5)
}

const PBitCodes6: [256] PBitCode = #run
{
    return pbitCodes(6)
}

const PBitCodes7: [256] PBitCode = #run
{
    return pbitCodes(7)
}

// The squared errors of the shared p-bit search, for every value and p-bit, from the widened code
// and the value as fractions: exact in f64 for a low endpoint, rounded to f32 for a high one.
struct SharedSquares
{
    low:  [256, 2] f64
    high: [256, 2] f32
}

const SharedSquares6: SharedSquares = #run
{
    var result: SharedSquares
    for value in 256
    {
        for parity in 2
        {
            let expanded = PBitCodes6[value].expanded[parity]
            let delta    = cast(f32, expanded) / 255.0_f32 - Fractions[value]
            let square   = cast(f64, delta) * cast(f64, delta)
            result.low[value, parity]  = square
            result.high[value, parity] = cast(f32, square)
        }
    }

    return result
}

// Returns the codes of `determine_unique_pbits` and `determine_shared_pbits` for `bits`-bit
// endpoints, for every value and p-bit. The scaled value rounds on its own, as the reference
// computes it.
#[Swag.Safety(.Overflow, false)]
func pbitCodes(bits: u32)->[256] PBitCode
{
    var result: [256] PBitCode
    let totalBits = bits + 1
    let maximum   = (1_s32 << totalBits) - 1
    for value in 256
    {
        let scaled = cast(f32, cast(f64, Fractions[value]) * cast(f64, maximum))
        for parity in 2
        {
            let p    = cast(s32, parity)
            let code = cast(u32, Math.clamp(cast(s32, (scaled - cast(f32, p)) / 2.0_f32 + 0.5_f32) * 2 + p, p, maximum - 1 + p))
            result[value].endpoint[parity] = cast(u8, code >> 1)
            result[value].expanded[parity] = cast(u8, expand(code, totalBits))
            let delta = cast(f32, cast(f64, result[value].expanded[parity]) - cast(f64, Fractions[value]) * 255.0)
            result[value].squares[parity] = cast(f64, delta) * cast(f64, delta)
        }
    }

    return result
}

// Returns `sum + square` rounded once to f32, as a fused multiply-add rounds it, for a `square`
// exact in f64.
//
// Rounding the f64 sum again to f32 is correct unless the f64 sum lands exactly halfway between
// two f32 values: only then does the rounding error of the f64 sum pick the side.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
func fusedAdd(sum: f32, square: f64)->f32
{
    let first = cast(f64, sum)
    let total = first + square
    let bits  = cast #bit(u64, total)
    if (bits & 0x1FFF_FFFF) == 0x1000_0000
    {
        let second = total - first
        let error  = (first - (total - second)) + (square - second)
        if error > 0
        {
            return cast(f32, cast #bit(f64, bits + 1))
        }

        if error < 0
        {
            return cast(f32, cast #bit(f64, bits - 1))
        }
    }

    return cast(f32, total)
}

// Picks a p-bit for each endpoint, as the reference `determine_unique_pbits` does, and returns
// the endpoints without it. The reference sums its squared errors with fused multiply-adds.
func uniquePBits(block: *Bc7Block, subset, components: u32, codes: [*] const PBitCode, values: SubsetEndpoints)
{
    var lowError0, lowError1, highError0, highError1: f32
    for c in components
    {
        let low  = codes + values.low[c]
        let high = codes + values.high[c]
        lowError0  = fusedAdd(lowError0, low.squares[0])
        lowError1  = fusedAdd(lowError1, low.squares[1])
        highError0 = fusedAdd(highError0, high.squares[0])
        highError1 = fusedAdd(highError1, high.squares[1])
    }

    let lowParity  = lowError1 < lowError0 ? 1_u32 : 0_u32
    let highParity = highError1 < highError0 ? 1_u32 : 0_u32
    block.pbits[subset * 2]     = cast(u8, lowParity)
    block.pbits[subset * 2 + 1] = cast(u8, highParity)
    for c in 4
    {
        block.low[subset * 4 + c]  = codes[values.low[c]].endpoint[lowParity]
        block.high[subset * 4 + c] = codes[values.high[c]].endpoint[highParity]
    }
}

// Picks the one p-bit both endpoints share, as the reference `determine_shared_pbits` does. Each
// component's two squared errors meet in a fused multiply-add before they join the sum.
func sharedPBits(block: *Bc7Block, subset, components: u32, values: SubsetEndpoints)
{
    var error0, error1: f32
    for c in components
    {
        let low  = values.low[c]
        let high = values.high[c]
        error0 += fusedAdd(SharedSquares6.high[high, 0], SharedSquares6.low[low, 0])
        error1 += fusedAdd(SharedSquares6.high[high, 1], SharedSquares6.low[low, 1])
    }

    let parity = error1 < error0 ? 1_u32 : 0_u32
    block.pbits[subset * 2]     = cast(u8, parity)
    block.pbits[subset * 2 + 1] = cast(u8, parity)
    for c in 4
    {
        block.low[subset * 4 + c]  = PBitCodes6[values.low[c]].endpoint[parity]
        block.high[subset * 4 + c] = PBitCodes6[values.high[c]].endpoint[parity]
    }
}

// Widens a `bits`-bit endpoint to 8 bits by replicating its top bits.
#[Swag.Inline]
func expand(value, bits: u32)->u32
{
    let shifted = (value << (8 - bits)) & 255
    return shifted | (shifted >> bits)
}

// Rescales an 8-bit endpoint to `top`, the largest value of a narrower precision.
#[Swag.Inline]
func requantize(value, top: u32)->u8 => cast(u8, (value * top + 127) / 255)

// Returns the endpoints of one subset, starting at endpoint value `first`.
#[Swag.Inline]
func endpointValues(unpacked: *const Unpacked, first, components: u32)->SubsetEndpoints
{
    var result: #returntype
    let values = unpacked.endpoints.buffer + first
    for c in 4
    {
        var source = c
        if components == 2
        {
            source = c == 3 ? 1 : 0
        }

        result.low[c]  = source < components ? values[source * 2] : 255
        result.high[c] = source < components ? values[source * 2 + 1] : 255
    }

    return result
}

// Moves the 2-bit fields of the low 32 bits of `value` to the low end of 4-bit fields.
#[Swag.Inline]
func spread2To4(value: u64)->u64
{
    var result = (value | (value << 16)) & 0x0000_FFFF_0000_FFFF
    result = (result | (result << 8)) & 0x00FF_00FF_00FF_00FF
    result = (result | (result << 4)) & 0x0F0F_0F0F_0F0F_0F0F
    return (result | (result << 2)) & 0x3333_3333_3333_3333
}

// Moves the 3-bit fields of the low 48 bits of `value` to the low end of 4-bit fields.
#[Swag.Inline]
func spread3To4(value: u64)->u64
{
    var result = (value & 0xFF_FFFF) | ((value & 0xFFFF_FF00_0000) << 8)
    result = (result & 0x0000_0FFF_0000_0FFF) | ((result & 0x00FF_F000_00FF_F000) << 4)
    result = (result & 0x003F_003F_003F_003F) | ((result & 0x0FC0_0FC0_0FC0_0FC0) << 2)
    return (result & 0x0707_0707_0707_0707) | ((result & 0x3838_3838_3838_3838) << 1)
}

// Gathers the low two bits of each 4-bit field of `value` into 2-bit fields.
#[Swag.Inline]
func gather4To2(value: u64)->u64
{
    var result = value & 0x3333_3333_3333_3333
    result = (result | (result >> 2)) & 0x0F0F_0F0F_0F0F_0F0F
    result = (result | (result >> 4)) & 0x00FF_00FF_00FF_00FF
    result = (result | (result >> 8)) & 0x0000_FFFF_0000_FFFF
    return (result | (result >> 16)) & 0xFFFF_FFFF
}

// Transcodes one UASTC block, checked with [[isValidBlock]], into one BC7 block at `target`.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func transcodeBc7(source: [*] const u8, target: [*] u8)
{
    let unpacked   = unpackPacked(source)
    let mode       = unpacked.mode
    let components = cast(u32, ModeComponents[mode])
    let endpoints  = unpacked.endpoints.buffer
    let weights    = unpacked.packedWeights[0]

    var block: Bc7Block
    switch mode
    {
    case 0, 5, 10, 12, 14, 15, 18:

        // One RGB, RGBA or luminance-alpha subset in BC7 mode 6, whose 4-bit indices hold every
        // weight precision.
        block.mode = 6
        uniquePBits(ref block, 0, components == 2 ? 4 : components, PBitCodes7.buffer, endpointValues(ref unpacked, 0, components))
        if components == 3
        {
            block.low[3], block.high[3] = 127
        }

        switch mode
        {
        case 18:

            // The 5-bit weights take 80 bits: the last four follow the first twelve.
            let rest = (weights >> 60) | (unpacked.packedWeights[1] << 4)
            for i in 16
            {
                let weight = i < 12 ? (weights >> (i * 5)) & 31 : (rest >> ((i - 12) * 5)) & 31
                block.colorIndices |= cast(u64, Index4From5[weight]) << (i * 4)
            }

        case 14:

            // Each 4-bit field holds at most 3 * 5, so the product carries into no other one.
            block.colorIndices = spread2To4(weights) * 5

        case 5, 12:

            // `2w` in every field, and its third bit brought down as the extra one.
            let spread = spread3To4(weights)
            block.colorIndices = (spread << 1) | ((spread >> 2) & 0x1111_1111_1111_1111)

        default:
            block.colorIndices = weights
        }

    case 1:

        // One RGB subset with 2-bit weights, written as BC7 mode 3 with both subsets equal.
        block.mode = 3
        uniquePBits(ref block, 0, 3, PBitCodes7.buffer, endpointValues(ref unpacked, 0, 3))
        for c in 3
        {
            block.low[4 + c]  = block.low[c]
            block.high[4 + c] = block.high[c]
        }

        block.low[3], block.high[3], block.low[7], block.high[7] = 0
        block.pbits[2]     = block.pbits[0]
        block.pbits[3]     = block.pbits[1]
        block.colorIndices = weights

    case 2, 4:

        // Two RGB subsets: mode 2 has 3-bit weights and BC7 mode 1's shared p-bit, mode 4 has
        // 2-bit weights and BC7 mode 3's two p-bits.
        block.mode      = mode == 2 ? 1 : 3
        block.partition = Bc7Patterns2Ids[unpacked.pattern]
        let invert = Bc7Invert2[unpacked.pattern]
        for subset in 2
        {
            let slot   = invert ? 1 - subset : subset
            let values = endpointValues(ref unpacked, subset * 6, 3)
            if mode == 2
            {
                sharedPBits(ref block, slot, 3, values)
            }
            else
            {
                uniquePBits(ref block, slot, 3, PBitCodes7.buffer, values)
                block.low[slot * 4 + 3], block.high[slot * 4 + 3] = 127
            }
        }

        block.colorIndices = weights

    case 3:

        // Three RGB subsets in BC7 mode 2, whose 5-bit endpoints have no p-bit.
        block.mode      = 2
        block.partition = Bc7Patterns3Ids[unpacked.pattern]
        let perm = cast(u32, Bc7Patterns3Perm[unpacked.pattern]) * 3
        for subset in 3
        {
            let slot = cast(u32, Bc7SubsetPerms[perm + subset])
            for c in 3
            {
                block.low[slot * 4 + c]  = requantize(endpoints[c * 2 + subset * 6], 31)
                block.high[slot * 4 + c] = requantize(endpoints[c * 2 + 1 + subset * 6], 31)
            }
        }

        block.colorIndices = weights

    case 7:

        // Two RGB subsets written as three BC7 mode 2 subsets, two of them equal.
        block.mode      = 2
        block.partition = Bc7Patterns7Ids[unpacked.pattern]
        let fold = cast(u32, Bc7Patterns7Fold[unpacked.pattern])
        for slot in 3
        {
            var subset: u32
            switch fold >> 1
            {
            case 0:  subset = slot <= 1 ? 0 : 1
            case 1:  subset = slot == 0 ? 0 : 1
            default: subset = slot == 0 or slot == 2 ? 0 : 1
            }

            if fold & 1
            {
                subset = 1 - subset
            }

            for c in 3
            {
                block.low[slot * 4 + c]  = requantize(endpoints[c * 2 + subset * 6], 31)
                block.high[slot * 4 + c] = requantize(endpoints[c * 2 + 1 + subset * 6], 31)
            }
        }

        block.colorIndices = weights

    case 6, 11, 13, 17:

        // Dual-plane modes in BC7 mode 5. BC7 interpolates alpha on the second plane and then
        // swaps it with the rotated component, where ASTC interpolates that component directly.
        block.mode     = 5
        block.rotation = (unpacked.planeSelector + 1) & 3
        if components == 2
        {
            let luminanceLow  = requantize(endpoints[0], 127)
            let luminanceHigh = requantize(endpoints[1], 127)
            for c in 3
            {
                block.low[c]  = luminanceLow
                block.high[c] = luminanceHigh
            }

            block.low[3]  = endpoints[2]
            block.high[3] = endpoints[3]
        }
        else
        {
            let selector = unpacked.planeSelector
            for astc in 4
            {
                var bc7 = astc
                if astc == selector
                {
                    bc7 = 3
                }
                else if astc == 3
                {
                    bc7 = selector
                }

                var lowValue, highValue = 255_u32
                if astc < components
                {
                    lowValue  = endpoints[astc * 2]
                    highValue = endpoints[astc * 2 + 1]
                }

                if bc7 < 3
                {
                    lowValue  = requantize(lowValue, 127)
                    highValue = requantize(highValue, 127)
                }

                block.low[bc7]  = cast(u8, lowValue)
                block.high[bc7] = cast(u8, highValue)
            }
        }

        // The planes interleave their weights. Mode 13 widens its 1-bit weights to 0 or 3.
        if mode == 13
        {
            block.colorIndices = (weights & 0x5555_5555) * 3
            block.alphaIndices = ((weights >> 1) & 0x5555_5555) * 3
        }
        else
        {
            block.colorIndices = gather4To2(weights)
            block.alphaIndices = gather4To2(weights >> 2)
        }

    case SolidMode:

        // A solid color: BC7 mode 6 when one p-bit reproduces every channel exactly, else mode 5.
        let color = unpacked.color
        var errors: [2] u32
        for c in 4
        {
            let value = (color >> (c * 8)) & 255
            errors[0] += Solid6Low[value].error
            errors[1] += Solid6High[value].error
        }

        if errors[0] and errors[1]
        {
            block.mode = 5
            for c in 3
            {
                let value = (color >> (c * 8)) & 255
                block.low[c]  = Solid5[value].low
                block.high[c] = Solid5[value].high
            }

            block.low[3], block.high[3] = cast(u8, color >> 24)
            block.colorIndices = cast(u64, SolidIndex5) * 0x5555_5555
        }
        else
        {
            block.mode = 6
            let parity = errors[1] < errors[0] ? 1_u32 : 0
            for c in 4
            {
                let value    = (color >> (c * 8)) & 255
                let solution = parity ? Solid6High[value] : Solid6Low[value]
                block.low[c]  = solution.low
                block.high[c] = solution.high
            }

            block.pbits[0], block.pbits[1] = cast(u8, parity)
            block.colorIndices = cast(u64, SolidIndex6) * 0x1111_1111_1111_1111
        }

    case 9, 16:

        // Two RGBA or luminance-alpha subsets in BC7 mode 7.
        block.mode      = 7
        block.partition = Bc7Patterns2Ids[unpacked.pattern]
        let invert = Bc7Invert2[unpacked.pattern]
        for subset in 2
        {
            let slot = invert ? 1 - subset : subset
            uniquePBits(ref block, slot, 4, PBitCodes5.buffer, endpointValues(ref unpacked, subset * components * 2, components))
        }

        block.colorIndices = weights
    }

    packBc7(ref block, target)
}

// Accumulates the bits of one full 128-bit block from its high end: each field pushed moves the
// earlier ones up, so the last one pushed ends at bit 0.
struct BitWriter
{
    low, high: u64
}

impl BitWriter
{
    // Pushes the `count` bits of `value`, from 1 to 63, under the earlier fields.
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd push(value: u64, count: u32)
    {
        .high = (.high << count) | (.low >> (64 - count))
        .low  = (.low << count) | value
    }
}

// The anchor texels of the second and third subsets of each BC7 partition, four bits each.
const Bc7Anchors: [2, 64] u8 = #run
{
    var result: [2, 64] u8
    for table in 2
    {
        for partition in 64
        {
            let shape = TextureBlocks.BlockPartitions[table, partition]
            for i in 16 where ((shape >> (32 + i)) & 1) != 0
            {
                let subset = cast(u32, (shape >> (i * 2)) & 3)
                if subset
                {
                    result[table, partition] |= cast(u8, i << ((subset - 1) * 4))
                }
            }
        }
    }

    return result
}

// The texels of the second subset of each two-subset BC7 partition, as 3-bit index masks.
const Bc7SecondSubset3: [64] u64 = #run
{
    var result: [64] u64
    for partition in 64
    {
        let shape = TextureBlocks.BlockPartitions[0, partition]
        for i in 16 where ((shape >> (i * 2)) & 3) == 1
        {
            result[partition] |= 7_u64 << (i * 3)
        }
    }

    return result
}

// Drops the top bit, which is zero, of the `bits`-bit index of texel `anchor`.
#[Swag.Inline]
func dropAnchorBit(indices: u64, anchor, bits: u32)->u64
{
    let below = (1_u64 << (anchor * bits + bits - 1)) - 1
    return (indices & below) | ((indices >> 1) & ~below)
}

// Packs `block` into 16 bytes, as the reference `encode_bc7_block` does: the endpoints of a subset
// swap, and its indices mirror, when its anchor index has its top bit set, which BC7 drops.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func packBc7(block: *Bc7Block, target: [*] u8)
{
    let mode       = block.mode
    let subsets    = cast(u32, Bc7Subsets[mode])
    let colorIndex = cast(u32, Bc7ColorIndex[mode])
    let separate   = mode == 4 or mode == 5

    // The anchor texel of each subset, and the index bits of each subset's texels.
    var anchors: [3] u32
    var masks:   [3] u64
    if subsets == 1
    {
        masks[0] = colorIndex == 4 ? Swag.U64.Max : 0xFFFF_FFFF
    }
    else
    {
        let shape  = TextureBlocks.BlockPartitions[subsets - 2, block.partition]
        let packed = cast(u32, Bc7Anchors[subsets - 2, block.partition])
        anchors[1] = packed & 15
        anchors[2] = packed >> 4
        if colorIndex == 3
        {
            masks[1] = Bc7SecondSubset3[block.partition]
            masks[0] = 0xFFFF_FFFF_FFFF ^ masks[1]
        }
        else
        {
            masks[1] = (shape & 0x5555_5555) * 3
            masks[2] = ((shape >> 1) & 0x5555_5555) * 3
            masks[0] = 0xFFFF_FFFF ^ masks[1] ^ masks[2]
        }
    }

    var colorIndices = block.colorIndices
    for subset in subsets
    {
        if (colorIndices >> (anchors[subset] * colorIndex + colorIndex - 1)) & 1
        {
            colorIndices ^= masks[subset]
            for c in (separate ? 3 : 4)
            {
                swap(ref block.low[subset * 4 + c], ref block.high[subset * 4 + c])
            }

            if not Bc7SharedPBits[mode]
            {
                swap(ref block.pbits[subset * 2], ref block.pbits[subset * 2 + 1])
            }
        }
    }

    // Mode 5 is the only separate-alpha mode written, with 2-bit alpha indices.
    var alphaIndices = block.alphaIndices
    if separate and (alphaIndices & 2)
    {
        alphaIndices ^= 0xFFFF_FFFF
        swap(ref block.low[3], ref block.high[3])
    }

    // Drop the anchor bits from the last one, so that the earlier positions hold.
    var indexBits = 16 * colorIndex - subsets
    if subsets == 3
    {
        colorIndices = dropAnchorBit(colorIndices, Math.max(anchors[1], anchors[2]), colorIndex)
        colorIndices = dropAnchorBit(colorIndices, Math.min(anchors[1], anchors[2]), colorIndex)
    }
    else if subsets == 2
    {
        colorIndices = dropAnchorBit(colorIndices, anchors[1], colorIndex)
    }

    colorIndices = dropAnchorBit(colorIndices, 0, colorIndex)
    if separate
    {
        colorIndices |= dropAnchorBit(alphaIndices, 0, 2) << indexBits
        indexBits    += 31
    }

    // The fields go from the last one, the indices, to the first one, the mode.
    var writer: BitWriter
    writer.push(colorIndices, indexBits)
    if Bc7HasPBits[mode]
    {
        for i in subsets
        {
            let subset = subsets - 1 - i
            if not Bc7SharedPBits[mode]
            {
                writer.push(block.pbits[subset * 2 + 1], 1)
            }

            writer.push(block.pbits[subset * 2], 1)
        }
    }

    let channels = mode >= 4 ? 4_u32 : 3_u32
    for i in channels
    {
        let c    = channels - 1 - i
        let bits = c == 3 ? cast(u32, Bc7AlphaBits[mode]) : cast(u32, Bc7ColorBits[mode])
        for j in subsets
        {
            let subset = subsets - 1 - j
            writer.push(block.high[subset * 4 + c], bits)
            writer.push(block.low[subset * 4 + c], bits)
        }
    }

    if subsets > 1
    {
        writer.push(block.partition, mode == 0 ? 4 : 6)
    }

    if separate
    {
        writer.push(block.rotation, 2)
    }

    writer.push(1_u64 << mode, mode + 1)

    let words = cast([*] u64, target)
    words[0] = Core.BIG_ENDIAN ? Swag.byteSwap(writer.low) : writer.low
    words[1] = Core.BIG_ENDIAN ? Swag.byteSwap(writer.high) : writer.high
}

// Transcodes `count` UASTC blocks of `source` to as many BC7 blocks.
func transcodeBlocksBc7(source: [..] const u8, count: u64)->Array!{u8} fail
{
    if count > source.count / BlockBytes
    {
        fail InvalidFormatError{"UASTC texture data is truncated"}
    }

    var result: #returntype
    result.resize(count * 16)
    let target = result.storage()
    for block in count
    {
        let blockSource = source.buffer + block * BlockBytes
        if not isValidBlock(blockSource)
        {
            fail InvalidFormatError{"UASTC block has an undefined mode or partition pattern"}
        }

        transcodeBc7(blockSource, target + block * 16)
    }

    return result
}
