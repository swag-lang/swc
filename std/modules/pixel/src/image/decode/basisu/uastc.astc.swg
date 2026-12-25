//! Format: UASTC LDR 4x4 to ASTC 4x4 transcoding.
//! Supported: Every one of the 19 UASTC modes, solid blocks as LDR void-extent blocks.
//! Role: This file rewrites one unpacked UASTC block as the ASTC block it encodes.
//
// @LICENCE: Apache-2.0
// @ORIGIN: Basis Universal transcoder, https://github.com/BinomialLLC/basis_universal
// @MODIFIED: Ported the ASTC block packing and its trit and quint encoding tables.
// @NOTICE: /THIRDPARTY.md#basis-universal
//
// UASTC is a denser coding of a subset of ASTC 4x4: the same endpoints in the same integer
// sequence ranges, the same weights, and partition patterns that are ASTC patterns. Transcoding
// writes those fields back with the ASTC block mode of each UASTC mode, so an ASTC decoder
// reproduces the UASTC texels exactly. One difference is handled here: an ASTC decoder applies
// blue contraction to RGB endpoints whose high sum is below their low sum, so such subsets swap
// their endpoints and mirror their weights.
#global namespace Uastc

using Core, Core.Errors

// The 11-bit ASTC block mode of each UASTC mode: weight grid, weight range and planes.
const AstcBlockModes: [19] u16 = [0x242, 0x42, 0x53, 0x42, 0x42, 0x53, 0x442, 0x42, 0, 0x42, 0x242, 0x442, 0x53, 0x441, 0x42, 0x242, 0x42, 0x442, 0x253]

// The ASTC color endpoint mode of each UASTC mode: 8 is RGB, 12 RGBA and 4 luminance-alpha.
const AstcEndpointModes: [19] u8 = [8, 8, 8, 8, 8, 8, 8, 8, 0, 12, 12, 12, 12, 12, 12, 4, 4, 4, 8]

// ASTC partition seed of each two-subset pattern, three-subset pattern, and mode 7 pattern.
const AstcSeeds2: [30] u16 = [28, 20, 16, 29, 91, 9, 107, 72, 149, 204, 50, 114, 496, 17, 78, 39, 252, 828, 43, 156, 116, 210, 476, 273, 684, 359, 246, 195, 694, 524]
const AstcSeeds3: [11] u16 = [260, 74, 32, 156, 183, 15, 745, 0, 335, 902, 254]
const AstcSeeds7: [19] u16 = [36, 48, 61, 137, 161, 183, 226, 281, 302, 307, 479, 495, 593, 594, 605, 799, 812, 988, 993]

// The 8 bits that code five trits, indexed by their base-3 value, first trit lowest.
const TritEncode: [243] u8 = [
    0, 1, 2, 4, 5, 6, 8, 9, 10, 16, 17, 18, 20, 21, 22, 24, 25, 26, 3, 7, 11, 19, 23, 27, 12, 13, 14, 32, 33, 34, 36, 37, 38, 40, 41, 42, 48, 49, 50, 52, 53, 54, 56, 57, 58, 35, 39,
    43, 51, 55, 59, 44, 45, 46, 64, 65, 66, 68, 69, 70, 72, 73, 74, 80, 81, 82, 84, 85, 86, 88, 89, 90, 67, 71, 75, 83, 87, 91, 76, 77, 78, 128, 129, 130, 132, 133, 134, 136, 137, 138, 144, 145, 146, 148, 149, 150, 152, 153, 154,
    131, 135, 139, 147, 151, 155, 140, 141, 142, 160, 161, 162, 164, 165, 166, 168, 169, 170, 176, 177, 178, 180, 181, 182, 184, 185, 186, 163, 167, 171, 179, 183, 187, 172, 173, 174, 192, 193, 194, 196, 197, 198, 200, 201, 202,
    208, 209, 210, 212, 213, 214, 216, 217, 218, 195, 199, 203, 211, 215, 219, 204, 205, 206, 96, 97, 98, 100, 101, 102, 104, 105, 106, 112, 113, 114, 116, 117, 118, 120, 121, 122, 99, 103, 107, 115, 119, 123, 108, 109, 110, 224,
    225, 226, 228, 229, 230, 232, 233, 234, 240, 241, 242, 244, 245, 246, 248, 249, 250, 227, 231, 235, 243, 247, 251, 236, 237, 238, 28, 29, 30, 60, 61, 62, 92, 93, 94, 156, 157, 158, 188, 189, 190, 220, 221, 222, 31, 63, 95, 159,
    191, 223, 124, 125, 126]

// The 7 bits that code three quints, indexed by their base-5 value, first quint lowest.
const QuintEncode: [125] u8 = [
    0, 1, 2, 3, 4, 8, 9, 10, 11, 12, 16, 17, 18, 19, 20, 24, 25, 26, 27, 28, 5, 13, 21, 29, 6, 32, 33, 34, 35, 36, 40, 41, 42, 43, 44, 48, 49, 50, 51, 52, 56, 57,
    58, 59, 60, 37, 45, 53, 61, 14, 64, 65, 66, 67, 68, 72, 73, 74, 75, 76, 80, 81, 82, 83, 84, 88, 89, 90, 91, 92, 69, 77, 85, 93, 22, 96, 97, 98, 99, 100, 104,
    105, 106, 107, 108, 112, 113, 114, 115, 116, 120, 121, 122, 123, 124, 101, 109, 117, 125, 30, 102, 103, 70, 71, 38, 110, 111, 78, 79, 46, 118, 119, 86, 87, 54,
    126, 127, 94, 95, 62, 39, 47, 55, 63, 31]

// The bits of one 128-bit block, written by position; bits past the block are dropped.
struct AstcBits
{
    low, high: u64
}

impl AstcBits
{
    #[Swag.Inline, Swag.Safety(.Overflow, false)]
    mtd put(position, value: u64, count: u32)
    {
        let bits = count >= 64 ? value : value & ((1_u64 << count) - 1)
        if position >= 128
        {
            return
        }

        if position >= 64
        {
            .high |= bits << (position - 64)
            return
        }

        .low |= bits << position
        if position + count > 64
        {
            .high |= bits >> (64 - position)
        }
    }
}

// Writes `count` coded values in bounded integer sequence encoding from `position`, with `bits`
// plain bits each and a trit (radix 3) or quint (radix 5) above them. A trailing partial group is
// written whole, with zero values: ASTC codes trailing zero digits with zero bits.
#[Swag.Safety(.Overflow, false)]
func putSequence(target: *AstcBits, position: u64, codes: [*] const u8, count, bits, radix: u32)
{
    var at = position
    if not radix
    {
        // The plain values of a UASTC mode fit in 64 bits.
        var sequence = 0_u64
        for i in count
        {
            sequence |= cast(u64, codes[i]) << (i * bits)
        }

        target.put(at, sequence, count * bits)
        return
    }

    let groupSize = radix == 3 ? 5_u32 : 3_u32
    let mask      = (1_u32 << bits) - 1
    var first     = 0_u32
    while first < count
    {
        var plain: [5] u32
        var digits     = 0_u32
        var multiplier = 1_u32
        for i in groupSize
        {
            let code = first + i < count ? cast(u32, codes[first + i]) : 0
            plain[i]   = code & mask
            digits     += (code >> bits) * multiplier
            multiplier *= radix
        }

        if radix == 3
        {
            let t          = cast(u64, TritEncode[digits])
            let firstPart  = cast(u64, plain[0]) | ((t & 3) << bits) | (cast(u64, plain[1]) << (2 + bits))
            let secondPart = ((t >> 2) & 3) |
                             (cast(u64, plain[2]) << 2) |
                             (((t >> 4) & 1) << (2 + bits)) |
                             (cast(u64, plain[3]) << (3 + bits)) |
                             (((t >> 5) & 3) << (3 + bits * 2)) |
                             (cast(u64, plain[4]) << (5 + bits * 2)) |
                             (((t >> 7) & 1) << (5 + bits * 3))
            target.put(at, firstPart | (secondPart << (bits * 2 + 2)), bits * 5 + 8)
            at += bits * 5 + 8
        }
        else
        {
            let q     = cast(u64, QuintEncode[digits])
            let group = cast(u64, plain[0]) |
                        ((q & 7) << bits) |
                        (cast(u64, plain[1]) << (3 + bits)) |
                        (((q >> 3) & 3) << (3 + bits * 2)) |
                        (cast(u64, plain[2]) << (5 + bits * 2)) |
                        (((q >> 5) & 3) << (5 + bits * 3))
            target.put(at, group, bits * 3 + 7)
            at += bits * 3 + 7
        }

        first += groupSize
    }
}

// Transcodes one UASTC block, checked with [[isValidBlock]], into one ASTC 4x4 block at `target`.
#[Swag.Safety(.Overflow | .BoundCheck, false)]
func transcodeAstc(source: [*] const u8, target: [*] u8)
{
    var unpacked = unpackPacked(source)
    let mode     = unpacked.mode
    var bits: AstcBits
    if mode == SolidMode
    {
        // An LDR void-extent block: its marker, all-ones extents, then each 8-bit channel
        // replicated to 16 bits.
        let color = cast(u64, unpacked.color)
        bits.low = 0xFFFF_FFFF_FFFF_FDFC
        for c in 4
        {
            let value = (color >> (c * 8)) & 255
            bits.high |= (value | (value << 8)) << (c * 16)
        }
    }
    else
    {
        let subsets     = cast(u32, ModeSubsets[mode])
        let components  = cast(u32, ModeComponents[mode])
        let planes      = unpacked.planeSelector < 4 ? 2_u32 : 1_u32
        let weightBits  = cast(u32, ModeWeightBits[mode])
        let valueCount  = components * 2 * subsets
        let weightCount = 16 * planes

        // Blue contraction would apply to an RGB subset whose high endpoint sums below its low
        // one: swap its endpoints and mirror its weights, which ASTC weights allow exactly. A
        // weight mirrors by flipping its bits, so the mirrored ones are flipped through a mask
        // over the packed weights, the first weight lowest.
        var mirror: [2] u64
        if components >= 3
        {
            let field = (1_u64 << weightBits) - 1
            for subset in subsets
            {
                let first   = subset * components * 2
                let lowSum  = cast(u32, unpacked.endpoints[first]) + unpacked.endpoints[first + 2] + unpacked.endpoints[first + 4]
                let highSum = cast(u32, unpacked.endpoints[first + 1]) + unpacked.endpoints[first + 3] + unpacked.endpoints[first + 5]
                if highSum >= lowSum
                {
                    continue
                }

                for c in components
                {
                    swap(ref unpacked.codes[first + c * 2], ref unpacked.codes[first + c * 2 + 1])
                }

                if subsets == 1
                {
                    // Every weight of every plane, up to the 80 bits of mode 18.
                    let total = weightCount * weightBits
                    mirror[0] = total >= 64 ? Swag.U64.Max : (1_u64 << total) - 1
                    mirror[1] = total > 64 ? (1_u64 << (total - 64)) - 1 : 0
                    continue
                }

                // A partitioned mode has a single plane, and its 16 weights fit in 64 bits.
                for texel in 16 where unpacked.subsetOf[texel] == subset
                {
                    mirror[0] |= field << (texel * weightBits)
                }
            }
        }

        // Block mode, partition count, then the endpoint mode alone or after the partition seed
        // with a zero class selector: every subset shares the same endpoint mode.
        let endpointMode = cast(u64, AstcEndpointModes[mode])
        var position     = 13_u64
        bits.put(0, AstcBlockModes[mode], 11)
        bits.put(11, subsets - 1, 2)
        if subsets == 1
        {
            bits.put(position, endpointMode, 4)
            position += 4
        }
        else
        {
            var seed = cast(u64, AstcSeeds2[unpacked.pattern])
            if subsets == 3
            {
                seed = AstcSeeds3[unpacked.pattern]
            }
            else if mode == 7
            {
                seed = AstcSeeds7[unpacked.pattern]
            }

            bits.put(position, seed, 10)
            bits.put(position + 10, (endpointMode << 2) & 63, 6)
            position += 16
        }

        if planes == 2
        {
            bits.put(128 - weightCount * weightBits - 2, unpacked.planeSelector, 2)
        }

        putSequence(ref bits, position, unpacked.codes.buffer, valueCount, ModeEndpointBits[mode], ModeEndpointRadix[mode])

        // The weights fill the block from its top bit down, each with its bits reversed: bit `p`
        // of the packed weights lands at bit `127 - p`, which reverses the whole 128 bits.
        bits.high |= Math.reverse(unpacked.packedWeights[0] ^ mirror[0])
        bits.low  |= Math.reverse(unpacked.packedWeights[1] ^ mirror[1])
    }

    let words = cast([*] u64, target)
    words[0] = Core.BIG_ENDIAN ? Swag.byteSwap(bits.low) : bits.low
    words[1] = Core.BIG_ENDIAN ? Swag.byteSwap(bits.high) : bits.high
}

// Transcodes `count` UASTC blocks of `source` to as many ASTC 4x4 blocks.
func transcodeBlocksAstc(source: [..] const u8, count: u64)->Array!{u8} fail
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

        transcodeAstc(blockSource, target + block * 16)
    }

    return result
}
