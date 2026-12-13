//! Format: ETC1S to ASTC 4x4 transcoding.
//! Supported: Opaque ETC1S slices, and slices with an alpha slice as dual-plane blocks.
//! Role: This file turns decoded ETC1S codebook indices directly into ASTC block bytes.
//
// ASTC 4x4 with two-bit weights interpolates like BC7 mode 5: endpoints at weights 0 and 64,
// inner colors at 21 and 43 of 64. Endpoints come from the same least-squares fit as the BC7
// transcode. Opaque blocks keep 8-bit RGB endpoints; with an alpha slice, a second weight plane
// carries the alpha selectors and the eight endpoints take 48 levels to fit beside both planes.
// These are the layouts of UASTC modes 1 and 11.

#global namespace Basisu

using Core

// ASTC block modes of a 4x4 grid of two-bit weights, in one plane or two.
const AstcSinglePlaneMode = 0x42_u64
const AstcDualPlaneMode   = 0x442_u64

// The 48 endpoint levels of a dual-plane block: their 8-bit values and the code nearest each byte.
const Levels48Start       = 100_u64
const Nearest48: [256] u8 = #run
{
    var result: [256] u8
    for value in 256
    {
        var best = 256_s32
        for code in 48
        {
            let distance = Math.abs(cast(s32, Uastc.EndpointValues[Levels48Start + code]) - cast(s32, value))
            if distance < best
            {
                best = distance
                result[value] = cast(u8, code)
            }
        }
    }

    return result
}

// Reverses the bit order of a 64-bit word.
#[Swag.Safety(.Overflow, false)]
func reverse64(value: u64)->u64
{
    var x = value
    x = ((x >> 1) & 0x5555_5555_5555_5555) | ((x & 0x5555_5555_5555_5555) << 1)
    x = ((x >> 2) & 0x3333_3333_3333_3333) | ((x & 0x3333_3333_3333_3333) << 2)
    x = ((x >> 4) & 0x0F0F_0F0F_0F0F_0F0F) | ((x & 0x0F0F_0F0F_0F0F_0F0F) << 4)
    return Swag.byteSwap(x)
}

// Spreads the 16 two-bit weights of `indices` to every other pair of bits, for two planes.
#[Swag.Safety(.Overflow, false)]
func spreadPairs(indices: u32)->u64
{
    var x = cast(u64, indices)
    x = (x | (x << 16)) & 0x0000_FFFF_0000_FFFF
    x = (x | (x << 8)) & 0x00FF_00FF_00FF_00FF
    x = (x | (x << 4)) & 0x0F0F_0F0F_0F0F_0F0F
    x = (x | (x << 2)) & 0x3333_3333_3333_3333
    return x
}

// Writes 8 trit-coded values of 4 plain bits each, 45 bits, at bit 17 of `low` and `high`.
#[Swag.Safety(.Overflow, false)]
func putTrits(low, high: *u64, codes: [8] u32)
{
    var stream: u64
    var at = 0_u32
    for group in 2
    {
        let first  = group * 5
        let count  = group ? 3_u32 : 5
        var digits = 0_u32
        var scale  = 1_u32
        for i in count
        {
            digits += (codes[first + i] >> 4) * scale
            scale  *= 3
        }

        // Plain bits of each value, then its share of the 8 bits that code the group's trits.
        let trits          = cast(u64, Uastc.TritEncode[digits])
        let parts: [5] u32 = [2, 2, 1, 2, 1]
        var tritBit        = 0_u32
        for i in count
        {
            stream  |= cast(u64, codes[first + i] & 15) << at
            at      += 4
            stream  |= ((trits >> tritBit) & ((1_u64 << parts[i]) - 1)) << at
            at      += parts[i]
            tritBit += parts[i]
        }
    }

    deref low  |= stream << 17
    deref high |= stream >> 47
}

impl Etc1sCodebook
{
    // Writes one ASTC 4x4 block per ETC1S block. `alpha` holds the alpha slice, or is empty.
    #[Swag.Safety(.Overflow | .BoundCheck, false)]
    mtd transcodeAstc(color, alpha: [..] const Etc1sBlock)->Array!{u8}
    {
        var result: #returntype
        result.resize(color.count * 16)
        let target = result.storage()

        // Fits are computed the first time a block uses their selector.
        var fits: Array!{Bc7SelectorFit}
        fits.resize(.selectors.count)

        for block, index in color
        {
            // The fit of the BC7 transcode, with its 8-bit scale. It swaps the endpoints of
            // selectors whose first texel sits high, which mirrors every index.
            let colorFit   = .selectorFit(ref fits, block.selector)
            var endpoints  = cast([16] u8, fitEndpoints(.palettes[block.endpoint], colorFit.alphaLow, colorFit.alphaHigh))
            var colorIndex = .selectors[block.selector]
            if colorIndex & 2
            {
                colorIndex ^= 0xFFFF_FFFF
            }

            var low, high: u64
            if not alpha.count
            {
                // An RGB endpoint pair whose high sum is below its low one would be decoded with
                // blue contraction: swap the endpoints and mirror the weights instead.
                if cast(u32, endpoints[4]) + endpoints[5] + endpoints[6] < cast(u32, endpoints[0]) + endpoints[1] + endpoints[2]
                {
                    for c in 3
                    {
                        swap(ref endpoints[c], ref endpoints[4 + c])
                    }

                    colorIndex ^= 0xFFFF_FFFF
                }

                // Mode, one partition, endpoint mode 8 (RGB), then low and high red, green and blue.
                low = AstcSinglePlaneMode | (8 << 13)
                for c in 3
                {
                    low |= cast(u64, endpoints[c]) << (17 + c * 16)
                    low |= cast(u64, endpoints[4 + c]) << (25 + c * 16)
                }

                // The 8 bits from 65, blue high, cross into the high word; weights end the block, bit-reversed.
                high = (cast(u64, endpoints[6]) >> 7) | (reverse64(cast(u64, colorIndex)))
            }
            else
            {
                // Alpha from the green of the alpha slice's fit, its weights in the second plane.
                let alphaBlock = alpha[index]
                let alphaFit   = .selectorFit(ref fits, alphaBlock.selector)
                let alphaEnds  = cast([16] u8, fitEndpoints(.palettes[alphaBlock.endpoint], alphaFit.alphaLow, alphaFit.alphaHigh))
                var alphaIndex = .selectors[alphaBlock.selector]
                if alphaIndex & 2
                {
                    alphaIndex ^= 0xFFFF_FFFF
                }

                var codes: [8] u32
                for c in 3
                {
                    codes[c * 2]     = Nearest48[endpoints[c]]
                    codes[c * 2 + 1] = Nearest48[endpoints[4 + c]]
                }

                codes[6] = Nearest48[alphaEnds[1]]
                codes[7] = Nearest48[alphaEnds[5]]

                // Blue contraction compares the decoded sums. Swapping whole endpoints mirrors the
                // weights of both planes.
                var lowSum, highSum: u32
                for c in 3
                {
                    lowSum  += Uastc.EndpointValues[Levels48Start + codes[c * 2]]
                    highSum += Uastc.EndpointValues[Levels48Start + codes[c * 2 + 1]]
                }

                if highSum < lowSum
                {
                    for c in 4
                    {
                        swap(ref codes[c * 2], ref codes[c * 2 + 1])
                    }

                    colorIndex ^= 0xFFFF_FFFF
                    alphaIndex ^= 0xFFFF_FFFF
                }

                // Mode, one partition, endpoint mode 12 (RGBA), the 45 endpoint bits, then the
                // alpha channel selector at 62 below the 64 weight bits, two per texel and plane.
                low = AstcDualPlaneMode | (12 << 13) | (3_u64 << 62)
                putTrits(ref low, ref high, codes)
                high = reverse64(spreadPairs(colorIndex) | (spreadPairs(alphaIndex) << 2))
            }

            let words = cast([*] u64, target + index * 16)
            words[0] = Core.BIG_ENDIAN ? Swag.byteSwap(low) : low
            words[1] = Core.BIG_ENDIAN ? Swag.byteSwap(high) : high
        }

        return result
    }
}
