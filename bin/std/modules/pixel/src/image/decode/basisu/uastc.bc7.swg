//! Format: UASTC LDR 4x4 to BC7 transcoding.
//! Supported: Every one of the 19 UASTC modes, each written as the BC7 mode the reference
//!            transcoder picks for it.
//! Role: This file turns one unpacked UASTC block directly into BC7 block bytes.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Ported the UASTC to BC7 conversion and the BC7 block packing.
// @NOTICE: /bin/THIRDPARTY.md#basis-universal
//
// UASTC was designed so that each mode maps onto one BC7 mode: the weights keep their values and
// only the endpoints are requantized, with the BC7 p-bits that land closest to the ASTC endpoints.
// The partition patterns UASTC allows are those that BC7 shares, possibly with the subsets swapped
// or, for mode 7, a two-subset pattern written as a three-subset BC7 pattern.
#global namespace Uastc

using Core

// BC7 pattern of each two-subset UASTC pattern, and whether its subsets are swapped.
const Bc7Patterns2Ids: [30] u8 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 29, 32, 33, 52]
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
const Bc7Subsets:      [8] u8 = [3, 2, 3, 2, 1, 1, 1, 2]
const Bc7ColorIndex:   [8] u8 = [3, 3, 2, 2, 2, 2, 4, 2]
const Bc7AlphaIndex:   [8] u8 = [0, 0, 0, 0, 3, 2, 4, 2]
const Bc7ColorBits:    [8] u8 = [4, 6, 5, 7, 5, 7, 7, 5]
const Bc7AlphaBits:    [8] u8 = [0, 0, 0, 0, 6, 8, 7, 5]
const Bc7HasPBits:     [8] bool = [true, true, false, true, false, false, true, true]
const Bc7SharedPBits:  [8] bool = [false, true, false, false, false, false, false, false]

// Weight conversions to the 4-bit indices of BC7 mode 6.
const Index4From2: [4] u8  = [0, 5, 10, 15]
const Index4From3: [8] u8  = [0, 2, 4, 6, 9, 11, 13, 15]
const Index4From5: [32] u8 = [0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 6, 7, 8, 9, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15]

// Index of a solid color in BC7 modes 5 and 6, and its interpolation weight out of 64.
const SolidIndex5  = 1_u8
const SolidIndex6  = 5_u8
const SolidWeight  = 21_u32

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
    pbits:        [6] u8      // Low and high p-bit per subset.
    colorIndices: [16] u8
    alphaIndices: [16] u8
}

// Picks a p-bit for each endpoint, as the reference `determine_unique_pbits` does, and returns
// the endpoints without it.
#[Swag.Safety(.Overflow, false)]
func uniquePBits(block: *Bc7Block, subset, components, bits: u32, low, high: [4] f32)
{
    let totalBits = bits + 1
    let maximum   = (1_s32 << totalBits) - 1
    let scale     = cast(f32, maximum)
    var lowError  = 1_000_000_000.0_f32
    var highError = 1_000_000_000.0_f32
    for parity in 2
    {
        let p = cast(s32, parity)
        var lowCodes, highCodes: [4] u32
        var errors: [2] f32
        for c in 4
        {
            lowCodes[c]  = cast(u32, Math.clamp(cast(s32, (low[c] * scale - cast(f32, p)) / 2.0_f32 + 0.5_f32) * 2 + p, p, maximum - 1 + p))
            highCodes[c] = cast(u32, Math.clamp(cast(s32, (high[c] * scale - cast(f32, p)) / 2.0_f32 + 0.5_f32) * 2 + p, p, maximum - 1 + p))
            if c < components
            {
                let lowExpanded  = expand(lowCodes[c], totalBits)
                let highExpanded = expand(highCodes[c], totalBits)
                let lowDelta     = cast(f32, lowExpanded) - low[c] * 255.0_f32
                let highDelta    = cast(f32, highExpanded) - high[c] * 255.0_f32
                errors[0] += lowDelta * lowDelta
                errors[1] += highDelta * highDelta
            }
        }

        if errors[0] < lowError
        {
            lowError = errors[0]
            block.pbits[subset * 2] = cast(u8, parity)
            for c in 4
            {
                block.low[subset * 4 + c] = cast(u8, lowCodes[c] >> 1)
            }
        }

        if errors[1] < highError
        {
            highError = errors[1]
            block.pbits[subset * 2 + 1] = cast(u8, parity)
            for c in 4
            {
                block.high[subset * 4 + c] = cast(u8, highCodes[c] >> 1)
            }
        }
    }
}

// Picks the one p-bit both endpoints share, as the reference `determine_shared_pbits` does.
#[Swag.Safety(.Overflow, false)]
func sharedPBits(block: *Bc7Block, subset, components, bits: u32, low, high: [4] f32)
{
    let totalBits = bits + 1
    let maximum   = (1_s32 << totalBits) - 1
    let scale     = cast(f32, maximum)
    var bestError = 1_000_000_000.0_f32
    for parity in 2
    {
        let p = cast(s32, parity)
        var lowCodes, highCodes: [4] u32
        var error: f32
        for c in 4
        {
            lowCodes[c]  = cast(u32, Math.clamp(cast(s32, (low[c] * scale - cast(f32, p)) / 2.0_f32 + 0.5_f32) * 2 + p, p, maximum - 1 + p))
            highCodes[c] = cast(u32, Math.clamp(cast(s32, (high[c] * scale - cast(f32, p)) / 2.0_f32 + 0.5_f32) * 2 + p, p, maximum - 1 + p))
            if c < components
            {
                let lowDelta  = cast(f32, expand(lowCodes[c], totalBits)) / 255.0_f32 - low[c]
                let highDelta = cast(f32, expand(highCodes[c], totalBits)) / 255.0_f32 - high[c]
                error += lowDelta * lowDelta + highDelta * highDelta
            }
        }

        if error < bestError
        {
            bestError = error
            block.pbits[subset * 2]     = cast(u8, parity)
            block.pbits[subset * 2 + 1] = cast(u8, parity)
            for c in 4
            {
                block.low[subset * 4 + c]  = cast(u8, lowCodes[c] >> 1)
                block.high[subset * 4 + c] = cast(u8, highCodes[c] >> 1)
            }
        }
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

// The endpoints of one subset as fractions, red, green, blue and alpha. Two components are
// luminance and alpha; an opaque block has an alpha of one.
func endpointFractions(unpacked: *const Unpacked, first, components: u32, low, high: *[4] f32)
{
    let values = unpacked.endpoints.buffer + first
    for c in 4
    {
        var source = c
        if components == 2
        {
            source = c == 3 ? 1 : 0
        }

        if source < components
        {
            (deref low)[c]  = cast(f32, values[source * 2]) / 255.0_f32
            (deref high)[c] = cast(f32, values[source * 2 + 1]) / 255.0_f32
        }
        else
        {
            (deref low)[c]  = 1.0_f32
            (deref high)[c] = 1.0_f32
        }
    }
}

// Transcodes one UASTC block, checked with [[isValidBlock]], into one BC7 block at `target`.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func transcodeBc7(source: [*] const u8, target: [*] u8)
{
    let unpacked = unpack(source)
    let mode       = unpacked.mode
    let components = cast(u32, ModeComponents[mode])
    let endpoints  = unpacked.endpoints.buffer
    let weights    = unpacked.weights.buffer

    var block: Bc7Block
    var low, high: [4] f32
    switch mode
    {
    case 0, 5, 10, 12, 14, 15, 18:
        // One RGB, RGBA or luminance-alpha subset in BC7 mode 6, whose 4-bit indices hold every
        // weight precision.
        block.mode = 6
        endpointFractions(ref unpacked, 0, components, ref low, ref high)
        uniquePBits(ref block, 0, components == 2 ? 4 : components, 7, low, high)
        if components == 3
        {
            block.low[3], block.high[3] = 127
        }

        for i in 16
        {
            let weight = weights[i]
            switch mode
            {
            case 18:    block.colorIndices[i] = Index4From5[weight]
            case 14:    block.colorIndices[i] = Index4From2[weight]
            case 5, 12: block.colorIndices[i] = Index4From3[weight]
            default:    block.colorIndices[i] = weight
            }
        }

    case 1:
        // One RGB subset with 2-bit weights, written as BC7 mode 3 with both subsets equal.
        block.mode = 3
        endpointFractions(ref unpacked, 0, 3, ref low, ref high)
        uniquePBits(ref block, 0, 3, 7, low, high)
        for c in 3
        {
            block.low[4 + c]  = block.low[c]
            block.high[4 + c] = block.high[c]
        }

        block.low[3], block.high[3], block.low[7], block.high[7] = 0
        block.pbits[2] = block.pbits[0]
        block.pbits[3] = block.pbits[1]
        Memory.copy(block.colorIndices.buffer, weights, 16)

    case 2, 4:
        // Two RGB subsets: mode 2 has 3-bit weights and BC7 mode 1's shared p-bit, mode 4 has
        // 2-bit weights and BC7 mode 3's two p-bits.
        block.mode      = mode == 2 ? 1 : 3
        block.partition = Bc7Patterns2Ids[unpacked.pattern]
        let invert = Bc7Invert2[unpacked.pattern]
        for subset in 2
        {
            let slot = invert ? 1 - subset : subset
            endpointFractions(ref unpacked, subset * 6, 3, ref low, ref high)
            if mode == 2
            {
                sharedPBits(ref block, slot, 3, 6, low, high)
            }
            else
            {
                uniquePBits(ref block, slot, 3, 7, low, high)
                block.low[slot * 4 + 3], block.high[slot * 4 + 3] = 127
            }
        }

        Memory.copy(block.colorIndices.buffer, weights, 16)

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

        Memory.copy(block.colorIndices.buffer, weights, 16)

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

        Memory.copy(block.colorIndices.buffer, weights, 16)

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

        for i in 16
        {
            let first  = weights[i * 2]
            let second = weights[i * 2 + 1]
            block.colorIndices[i] = mode == 13 ? (first ? 3 : 0) : first
            block.alphaIndices[i] = mode == 13 ? (second ? 3 : 0) : second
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
            Memory.set(block.colorIndices.buffer, SolidIndex5, 16)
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
            Memory.set(block.colorIndices.buffer, SolidIndex6, 16)
        }

    case 9, 16:
        // Two RGBA or luminance-alpha subsets in BC7 mode 7.
        block.mode      = 7
        block.partition = Bc7Patterns2Ids[unpacked.pattern]
        let invert = Bc7Invert2[unpacked.pattern]
        for subset in 2
        {
            let slot = invert ? 1 - subset : subset
            endpointFractions(ref unpacked, subset * components * 2, components, ref low, ref high)
            uniquePBits(ref block, slot, 4, 5, low, high)
        }

        Memory.copy(block.colorIndices.buffer, weights, 16)
    }

    packBc7(ref block, target)
}

// Accumulates the bits of one 128-bit block from its low end.
struct BitWriter
{
    words:    [2] u64
    position: u32
}

impl BitWriter
{
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd write(value, count: u32)
    {
        let bits = cast(u64, value)
        if .position < 64
        {
            .words[0] |= bits << .position
            if .position + count > 64
            {
                .words[1] |= bits >> (64 - .position)
            }
        }
        else
        {
            .words[1] |= bits << (.position - 64)
        }

        .position += count
    }
}

// Packs `block` into 16 bytes, as the reference `encode_bc7_block` does: the endpoints of a subset
// swap, and its indices mirror, when its anchor index has its top bit set, which BC7 drops.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func packBc7(block: *Bc7Block, target: [*] u8)
{
    let mode       = block.mode
    let subsets    = cast(u32, Bc7Subsets[mode])
    let colorIndex = cast(u32, Bc7ColorIndex[mode])
    let alphaIndex = cast(u32, Bc7AlphaIndex[mode])
    let separate   = mode == 4 or mode == 5
    let shape      = subsets == 1 ? 1_u64 << 32 : TextureBlocks.BlockPartitions[subsets - 2, block.partition]

    // The anchor texel of each subset.
    var anchors: [3] u32
    let anchorMask = cast(u32, (shape >> 32) & 0xFFFF)
    for i in 16 where ((anchorMask >> i) & 1) != 0
    {
        anchors[(shape >> (i * 2)) & 3] = i
    }

    for subset in subsets
    {
        let anchor = anchors[subset]
        if (block.colorIndices[anchor] & (1 << (colorIndex - 1))) != 0
        {
            for i in 16 where ((shape >> (i * 2)) & 3) == subset
            {
                block.colorIndices[i] = cast(u8, ((1 << colorIndex) - 1) - block.colorIndices[i])
            }

            for c in (separate ? 3 : 4)
            {
                swap(ref block.low[subset * 4 + c], ref block.high[subset * 4 + c])
            }

            if not Bc7SharedPBits[mode]
            {
                swap(ref block.pbits[subset * 2], ref block.pbits[subset * 2 + 1])
            }
        }

        if separate and (block.alphaIndices[anchor] & (1 << (alphaIndex - 1))) != 0
        {
            for i in 16
            {
                block.alphaIndices[i] = cast(u8, ((1 << alphaIndex) - 1) - block.alphaIndices[i])
            }

            swap(ref block.low[3], ref block.high[3])
        }
    }

    var writer: BitWriter
    writer.write(1 << mode, mode + 1)
    if separate
    {
        writer.write(block.rotation, 2)
    }

    if subsets > 1
    {
        writer.write(block.partition, mode == 0 ? 4 : 6)
    }

    for c in (mode >= 4 ? 4 : 3)
    {
        let bits = c == 3 ? cast(u32, Bc7AlphaBits[mode]) : cast(u32, Bc7ColorBits[mode])
        for subset in subsets
        {
            writer.write(block.low[subset * 4 + c], bits)
            writer.write(block.high[subset * 4 + c], bits)
        }
    }

    if Bc7HasPBits[mode]
    {
        for subset in subsets
        {
            writer.write(block.pbits[subset * 2], 1)
            if not Bc7SharedPBits[mode]
            {
                writer.write(block.pbits[subset * 2 + 1], 1)
            }
        }
    }

    for i in 16
    {
        let isAnchor = i == anchors[0] or (subsets > 1 and i == anchors[1]) or (subsets > 2 and i == anchors[2])
        writer.write(block.colorIndices[i], isAnchor ? colorIndex - 1 : colorIndex)
    }

    if separate
    {
        for i in 16
        {
            writer.write(block.alphaIndices[i], i == 0 ? alphaIndex - 1 : alphaIndex)
        }
    }

    let words = cast([*] u64, target)
    words[0] = Core.BIG_ENDIAN ? Swag.byteSwap(writer.words[0]) : writer.words[0]
    words[1] = Core.BIG_ENDIAN ? Swag.byteSwap(writer.words[1]) : writer.words[1]
}

// Transcodes `count` UASTC blocks of `source` to as many BC7 blocks.
func transcodeBlocksBc7(source: [..] const u8, count: u64)->Array!{u8} fail
{
    if count > source.count / BlockBytes
    {
        fail InvalidFormatError{"UASTC texture data is truncated"}
    }

    for block in count where not isValidBlock(source.buffer + block * BlockBytes)
    {
        fail InvalidFormatError{"UASTC block has an undefined mode or partition pattern"}
    }

    var result: #returntype
    result.resize(count * 16)
    let target = result.storage()
    for block in count
    {
        transcodeBc7(source.buffer + block * BlockBytes, target + block * 16)
    }

    return result
}
