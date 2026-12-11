//! Format: ETC1S to BC7 transcoding.
//! Supported: Opaque and alpha ETC1S slices, written as BC7 mode 5 blocks.
//! Role: This file turns decoded ETC1S codebook indices directly into BC7 block bytes.
//
// An ETC1S block holds four colors on a gray line through its base color, picked per texel by a
// two-bit selector. BC7 mode 5 has the same shape: two endpoints, four interpolated colors and
// two-bit indices, with an independent alpha line for the alpha slice. Selectors become indices
// unchanged; the endpoints are the least-squares fit of the four colors to the BC7 weights.

#global namespace Basisu

using Core

// BC7 interpolation weights of two-bit indices, out of 64.
const Bc7Weights2: [4] s32 = [0, 21, 43, 64]

// Fits endpoints to a four-entry palette: entry `i` sits at weight `Bc7Weights2[i]`, and counts
// how many texels use it. Returns the two endpoints of one channel.
func fitLine(palette: [4] s32, counts: [4] u32)->{low: f64, high: f64}
{
    var a, b, c, x0, x1: f64
    for i in 4
    {
        // A small weight on every entry keeps the system solvable when one selector covers the block.
        let weight = cast(f64, counts[i]) * 16 + 1
        let w      = Bc7Weights2[i] / 64.0
        let v      = cast(f64, palette[i])
        a += weight * (1 - w) * (1 - w)
        b += weight * (1 - w) * w
        c += weight * w * w
        x0 += weight * (1 - w) * v
        x1 += weight * w * v
    }

    let det = a * c - b * b
    return {(x0 * c - x1 * b) / det, (x1 * a - x0 * b) / det}
}

#[Swag.Inline]
func quantize(value: f64, bits: u32)->u32
{
    let top = cast(f64, (1 << bits) - 1)
    return cast(u32, Math.clamp(Math.round(value * top / 255.0), 0.0, top))
}

// Appends `count` bits of `value` to a 128-bit block, from the least significant end.
struct Bc7Writer
{
    words:    [2] u64
    position: u32
}

impl Bc7Writer
{
    #[Swag.Inline]
    mtd put(value: u32, count: u32)
    {
        let word  = .position / 64
        let shift = .position % 64
        .words[word] |= cast(u64, value) << shift
        if shift + count > 64
        {
            .words[1] |= cast(u64, value) >> (64 - shift)
        }

        .position += count
    }
}

impl Etc1sCodebook
{
    // Fits the endpoints of the RGB channels, or with `green` of the green channel alone into
    // the first entry, which carries alpha in an alpha slice.
    mtd fitEndpoints(block: Etc1sBlock, green: bool, low, high: *[3] u32, bits: u32)
    {
        let palette  = .endpoints[block.endpoint].colors()
        let selector = .selectors[block.selector]
        var counts: [4] u32
        for texel in 16
        {
            counts[(selector >> (texel * 2)) & 3] += 1
        }

        for i in green ? 1 : 3
        {
            let channel = green ? 1 : i
            var values: [4] s32
            for entry in 4
            {
                let color = palette[entry]
                values[entry] = channel == 0 ? color.r : (channel == 1 ? color.g : color.b)
            }

            let line = fitLine(values, counts)
            (deref low)[i]  = quantize(line.low, bits)
            (deref high)[i] = quantize(line.high, bits)
        }
    }

    // Writes one BC7 mode 5 block per ETC1S block. `alpha` holds the alpha slice, or is empty.
    mtd transcodeBc7(color, alpha: [..] const Etc1sBlock)->Array!{u8}
    {
        var result: #returntype
        result.resize(color.count * 16)
        let target = result.storage()
        for block, index in color
        {
            var lowColor, highColor: [3] u32
            .fitEndpoints(block, false, ref lowColor, ref highColor, 7)
            var colorIndices = .selectors[block.selector]
            if colorIndices & 2
            {
                swap(ref lowColor, ref highColor)
                colorIndices ^= 0xFFFF_FFFF
            }

            var lowAlpha, highAlpha: [3] u32 = [255, 0, 0]
            var alphaIndices: u32
            if alpha.count
            {
                .fitEndpoints(alpha[index], true, ref lowAlpha, ref highAlpha, 8)
                alphaIndices = .selectors[alpha[index].selector]
                if alphaIndices & 2
                {
                    swap(ref lowAlpha, ref highAlpha)
                    alphaIndices ^= 0xFFFF_FFFF
                }
            }

            // Mode 5: mode bits, no rotation, 7-bit color and 8-bit alpha endpoints, then the
            // color and alpha indices with a one-bit anchor each.
            var writer: Bc7Writer
            writer.put(1 << 5, 6)
            writer.put(0, 2)
            for channel in 3
            {
                writer.put(lowColor[channel], 7)
                writer.put(highColor[channel], 7)
            }

            writer.put(lowAlpha[0], 8)
            writer.put(highAlpha[0], 8)
            writer.put(colorIndices & 1, 1)
            for texel in 1 until 16
            {
                writer.put((colorIndices >> (texel * 2)) & 3, 2)
            }

            writer.put(alphaIndices & 1, 1)
            for texel in 1 until 16
            {
                writer.put((alphaIndices >> (texel * 2)) & 3, 2)
            }

            let words = cast([*] u64, target + index * 16)
            words[0] = Core.BIG_ENDIAN ? Swag.byteSwap(writer.words[0]) : writer.words[0]
            words[1] = Core.BIG_ENDIAN ? Swag.byteSwap(writer.words[1]) : writer.words[1]
        }

        return result
    }
}
