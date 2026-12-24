//! Format: ETC1S to BC7 transcoding.
//! Supported: Opaque and alpha ETC1S slices, written as BC7 mode 5 blocks.
//! Role: This file turns decoded ETC1S codebook indices directly into BC7 block bytes.
//
// An ETC1S block holds four colors on a gray line through its base color, picked per texel by a
// two-bit selector. BC7 mode 5 has the same shape: two endpoints, four interpolated colors and
// two-bit indices, with an independent alpha line for the alpha slice. Selectors become indices
// unchanged; the endpoints are the least-squares fit of the four colors to the BC7 weights.

#global namespace Basisu

using Core, Core.Math

// BC7 interpolation weights of two-bit indices, out of 64.
const Bc7Weights2: [4] f64 = [0, 21, 43, 64]

// Fractional bits of the fixed-point fit weights.
const FitShift = 16_u32

// The least-squares fit of one selector entry. Each endpoint channel is a weighted sum of the
// four palette values of that channel, so the weights depend on the selector alone: entry `i`
// sits at weight `Bc7Weights2[i]` and counts how many texels use it.
struct Bc7SelectorFit
{
    colorLow:  [4] s32     // Weights of the four entries, scaled to 7-bit endpoints.
    colorHigh: [4] s32
    alphaLow:  [4] s32     // Weights of the four entries, scaled to 8-bit endpoints.
    alphaHigh: [4] s32
    indices:   u32     // BC7 indices with the anchor bit of the first texel dropped.
    ready:     bool
}

impl Bc7SelectorFit
{
    func compute(selector: u32)->Bc7SelectorFit
    {
        var counts: [4] u32
        for texel in 16
        {
            counts[(selector >> (texel * 2)) & 3] += 1
        }

        // A small weight on every entry keeps the system solvable when one selector covers the block.
        var weights: [4] f64
        var a, b, c: f64
        for i in 4
        {
            weights[i] = cast(f64, counts[i]) * 16 + 1
            let w = Bc7Weights2[i] / 64.0
            a += weights[i] * (1 - w) * (1 - w)
            b += weights[i] * (1 - w) * w
            c += weights[i] * w * w
        }

        let det = a * c - b * b
        var low, high: [4] f64
        for i in 4
        {
            let w = Bc7Weights2[i] / 64.0
            low[i]  = weights[i] * ((1 - w) * c - w * b) / det
            high[i] = weights[i] * (w * a - (1 - w) * b) / det
        }

        // BC7 implies a zero high bit for the first index: swap the endpoints and mirror the
        // indices when the first texel sits on the upper half of the line.
        var indices = selector
        if indices & 2
        {
            swap(ref low, ref high)
            indices ^= 0xFFFF_FFFF
        }

        func fixed(weights: [4] f64, top: f64)->[4] s32
        {
            var result: #returntype
            for i in 4
            {
                result[i] = cast(s32, Math.round(weights[i] * top / 255.0 * cast(f64, 1 << FitShift)))
            }

            return result
        }

        return {
            colorLow: fixed(low, 127),
            colorHigh: fixed(high, 127),
            alphaLow: fixed(low, 255),
            alphaHigh: fixed(high, 255),
            indices: (indices >> 1) | (indices & 1),
            ready: true}
    }
}

// Rounds the weighted sum of the four palette entries of each channel, for the low and high
// endpoints. Bytes 0 to 3 hold the RGBA of the low endpoint and bytes 4 to 7 those of the high
// one, saturated to `0..255`.
#[Swag.Inline]
func fitEndpoints(palette: Simd.U8x16, low, high: [4] s32)->Simd.U8x16
{
    // One S32x4 per palette entry, with the channels in its lanes.
    let entries01 = Simd.widenLow(palette)
    let entries23 = Simd.widenHigh(palette)
    let entry0    = cast #bit(Simd.S32x4, Simd.widenLow(entries01))
    let entry1    = cast #bit(Simd.S32x4, Simd.widenHigh(entries01))
    let entry2    = cast #bit(Simd.S32x4, Simd.widenLow(entries23))
    let entry3    = cast #bit(Simd.S32x4, Simd.widenHigh(entries23))

    #[Swag.Inline]
    func weighted(entry0, entry1, entry2, entry3: Simd.S32x4, weights: [4] s32)->Simd.S32x4
    {
        let sum = entry0 * Simd.splat(weights[0]) +
                  entry1 * Simd.splat(weights[1]) +
                  entry2 * Simd.splat(weights[2]) +
                  entry3 * Simd.splat(weights[3])
        return (sum + Simd.splat(1_s32 << (FitShift - 1))) >> FitShift
    }

    let lowSum  = weighted(entry0, entry1, entry2, entry3, low)
    let highSum = weighted(entry0, entry1, entry2, entry3, high)
    let words   = cast #bit(Simd.S16x8, Simd.packUnsigned(lowSum, highSum))
    return Simd.packUnsigned(words, words)
}

impl Etc1sCodebook
{
    // Writes one BC7 mode 5 block per ETC1S block. `alpha` holds the alpha slice, or is empty.
    mtd transcodeBc7(color, alpha: [..] const Etc1sBlock)->Array!{u8}
    {
        var result: #returntype
        result.resize(color.count * 16)
        let target = result.storage()

        // Fits are computed the first time a block uses their selector.
        var fits: Array!{Bc7SelectorFit}
        fits.resize(.selectors.count)

        for block, index in color
        {
            // Color endpoints have 7 bits: `x - max(x - 127, 0)` saturates them at 127.
            let colorFit       = .selectorFit(ref fits, block.selector)
            let colorEndpoints = fitEndpoints(.palettes[block.endpoint], colorFit.colorLow, colorFit.colorHigh)
            let overflow       = Simd.subSaturating(colorEndpoints, Simd.splat(127_u8))
            let colorBytes     = cast([16] u8, Simd.subSaturating(colorEndpoints, overflow))

            // Without an alpha slice, both alpha endpoints are opaque.
            var lowAlpha, highAlpha: u32 = 255
            var alphaIndices:        u32
            if alpha.count
            {
                // The alpha slice carries alpha in its green channel.
                let alphaBlock     = alpha[index]
                let alphaFit       = .selectorFit(ref fits, alphaBlock.selector)
                let alphaEndpoints = fitEndpoints(.palettes[alphaBlock.endpoint], alphaFit.alphaLow, alphaFit.alphaHigh)
                let alphaBytes     = cast([16] u8, alphaEndpoints)
                lowAlpha     = alphaBytes[1]
                highAlpha    = alphaBytes[5]
                alphaIndices = alphaFit.indices
            }

            // Mode 5, from bit 0: the mode (bit 5 set), no rotation, the low and high 7-bit
            // endpoints of red, green and blue, the low and high 8-bit alpha endpoints, then the
            // 31 color and the 31 alpha index bits.
            var lowWord = 1_u64 << 5
            for channel in 3
            {
                lowWord |= cast(u64, colorBytes[channel]) << (8 + channel * 14)
                lowWord |= cast(u64, colorBytes[4 + channel]) << (15 + channel * 14)
            }

            lowWord |= (cast(u64, lowAlpha) << 50) | (cast(u64, highAlpha) << 58)
            let highWord = (cast(u64, highAlpha) >> 6) |
                           (cast(u64, colorFit.indices) << 2) |
                           (cast(u64, alphaIndices) << 33)

            let words = cast([*] u64, target + index * 16)
            words[0] = Core.BIG_ENDIAN ? Swag.byteSwap(lowWord) : lowWord
            words[1] = Core.BIG_ENDIAN ? Swag.byteSwap(highWord) : highWord
        }

        return result
    }

    // Returns the fit of `selector`, computing it on first use.
    #[Swag.Inline]
    mtd selectorFit(fits: *Array!{Bc7SelectorFit}, selector: u16)->*const Bc7SelectorFit
        where result from fits
    {
        let fit = ref (deref fits)[selector]
        if not fit.ready
        {
            deref fit = Bc7SelectorFit.compute(.selectors[selector])
        }

        return fit
    }
}
