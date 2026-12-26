//! Format: ETC1S to ETC2 transcoding.
//! Supported: Opaque ETC1S slices as ETC2 RGB blocks, and with an alpha slice as ETC2 RGBA blocks.
//! Role: This file turns decoded ETC1S codebook indices directly into ETC2 and EAC block bytes.
//
// An ETC1S block is an ETC1 block whose two halves share one base color and one intensity
// table: written in differential mode with a zero delta, it decodes to the same texels. The alpha
// slice carries four alpha levels in its green channel, which an EAC block approximates: each
// pair of alpha endpoint and set of used levels gets the EAC table, multiplier and base that
// keep those levels closest, searched once.

#global #[Swag.StrictSafety]
#global namespace Basisu

using Core

// ETC1 texel index of each ETC1S palette entry, from the darkest: -large, -small, +small, +large.
const Etc1IndexOfEntry: [4] u32 = [3, 2, 0, 1]

// EAC modifiers of each table.
const EacTables: [16, 8] s32 = [
    [-3, -6, -9, -15, 2, 5, 8, 14], [-3, -7, -10, -13, 2, 6, 9, 12], [-2, -5, -8, -13, 1, 4, 7, 12], [-2, -4, -6, -13, 1, 3, 5, 12],
    [-3, -6, -8, -12, 2, 5, 7, 11], [-3, -7, -9, -11, 2, 6, 8, 10], [-4, -7, -8, -11, 3, 6, 7, 10], [-3, -5, -8, -11, 2, 4, 7, 10],
    [-2, -6, -8, -10, 1, 5, 7, 9], [-2, -5, -8, -10, 1, 4, 7, 9], [-2, -4, -8, -10, 1, 3, 7, 9], [-2, -5, -7, -10, 1, 4, 6, 9],
    [-3, -4, -7, -10, 2, 3, 6, 9], [-1, -2, -3, -10, 0, 1, 2, 9], [-4, -6, -8, -9, 3, 5, 7, 8], [-3, -5, -7, -9, 2, 4, 6, 8]]

// The EAC block that stands for the alpha levels of one endpoint, as far as a block uses them.
struct EacFit
{
    base:   u8
    header: u8         // Multiplier in the high nibble, table in the low one.
    codes:  [4] u8     // EAC index of each palette entry.
    ready:  bool
}

// The ETC1 selector bytes 4 to 7 of an ETC1S selector entry.
func etc1Selectors(selector: u32)->u32
{
    var lsb, msb: u32
    for texel in 16
    {
        let index = Etc1IndexOfEntry[(selector >> (texel * 2)) & 3]
        let x     = cast(u32, texel) & 3
        let y     = cast(u32, texel) >> 2
        let bit   = x * 4 + y
        lsb |= (index & 1) << bit
        msb |= (index >> 1) << bit
    }

    return (msb >> 8) | ((msb & 255) << 8) | ((lsb >> 8) << 16) | ((lsb & 255) << 24)
}

// Returns the EAC block closest to the palette entries in `used` of four alpha `levels`.
#[Swag.Safety(.Overflow, false)]
func searchEacFit(levels: [4] s32, used: u32)->EacFit
{
    var lowest  = 255_s32
    var highest = 0_s32
    for i in 4 where ((used >> i) & 1) != 0
    {
        lowest  = Math.min(lowest, levels[i])
        highest = Math.max(highest, levels[i])
    }

    // One level: table 13 with multiplier 1 has a zero modifier at index 4.
    var result: #returntype
    result.ready = true
    if lowest == highest
    {
        result.base   = cast(u8, lowest)
        result.header = (1 << 4) | 13
        result.codes  = [4, 4, 4, 4]
        return result
    }

    var bestError = Swag.U32.Max
    for table in 16
    {
        let modifiers = EacTables[table]
        let span      = modifiers[7] - modifiers[3]
        let around    = (highest - lowest) / span
        for multiplier in Math.max(1, around - 1) to Math.min(15, around + 2)
        {
            var values: [8] s32
            for i in 4
            {
                if ((used >> i) & 1) == 0
                {
                    continue
                }

                // Each used level may sit exactly on each modifier.
                for j in 8
                {
                    let base = Math.clamp(levels[i] - modifiers[j] * multiplier, 0, 255)
                    for k in 8
                    {
                        values[k] = Math.clamp(base + modifiers[k] * multiplier, 0, 255)
                    }

                    var error: u32
                    var codes: [4] u8
                    for entry in 4 where ((used >> entry) & 1) != 0
                    {
                        var best = Swag.U32.Max
                        for k in 8
                        {
                            let delta = values[k] - levels[entry]
                            best = Math.min(best, (cast(u32, delta * delta) << 3) | cast(u32, k))
                        }

                        error        += best >> 3
                        codes[entry] = cast(u8, best & 7)
                    }

                    if error < bestError
                    {
                        bestError     = error
                        result.base   = cast(u8, base)
                        result.header = cast(u8, (multiplier << 4) | table)
                        result.codes  = codes
                    }
                }
            }
        }
    }

    return result
}

impl Etc1sCodebook
{
    // Writes one ETC2 block per ETC1S block: 8-byte RGB blocks, or with an alpha slice in
    // `alpha` 16-byte RGBA blocks of EAC alpha then color.
    #[Swag.Safety(.Overflow, false)]
    mtd transcodeEtc2(color, alpha: [..] const Etc1sBlock)->Array!{u8}
    {
        let size = alpha.count ? 16_u64 : 8
        var result: #returntype
        result.resize(color.count * size)
        let target = result.toSlice()

        // Selector bytes are shared by every block that uses their entry.
        var selectorBytes: Array!{u32}
        selectorBytes.resize(.selectors.count)
        for selector, i in .selectors
        {
            selectorBytes[i] = etc1Selectors(selector)
        }

        // EAC fits are searched the first time a block uses their endpoint and levels.
        var fits: Array!{EacFit}
        if alpha.count
        {
            fits.resize(.endpoints.count * 16)
        }

        for block, index in color
        {
            let out = target[index * size until (index + 1) * size]
            if alpha.count
            {
                .writeEac(ref fits, alpha[index], out)
            }

            // Differential mode with a zero delta: both halves take the base color and table.
            let endpoint = .endpoints[block.endpoint]
            let etc1     = out[size - 8 to]
            etc1[0] = endpoint.color5[0] << 3
            etc1[1] = endpoint.color5[1] << 3
            etc1[2] = endpoint.color5[2] << 3
            etc1[3] = (endpoint.intensity << 5) | (endpoint.intensity << 2) | 2
            let selectors = selectorBytes[block.selector]
            for i in 4
            {
                etc1[4 + i] = cast #wrap(u8, selectors >> (i * 8))
            }
        }

        return result
    }

    // Writes the EAC block of one alpha slice block, whose alpha is the green of its palette.
    #[Swag.Safety(.Overflow, false)]
    private mtd writeEac(fits: *Array!{EacFit}, block: Etc1sBlock, target: [..] u8)
    {
        let selector = .selectors[block.selector]
        var used     = 0_u32
        for texel in 16
        {
            used |= 1 << ((selector >> (texel * 2)) & 3)
        }

        let fit = ref (deref fits)[cast(u64, block.endpoint) * 16 + used]
        if not fit.ready
        {
            let palette         = cast([16] u8, .palettes[block.endpoint])
            let levels: [4] s32 = [cast(s32, palette[1]), cast(s32, palette[5]), cast(s32, palette[9]), cast(s32, palette[13])]
            deref fit = searchEacFit(levels, used)
        }

        // Column by column: EAC texel `i` is at row `i & 3` and column `i >> 2`.
        var bits = 0_u64
        for i in 16
        {
            let texel = (i & 3) * 4 + (i >> 2)
            let entry = (selector >> (texel * 2)) & 3
            bits |= cast(u64, fit.codes[entry]) << (45 - i * 3)
        }

        target[0] = fit.base
        target[1] = fit.header
        for i in 6
        {
            target[2 + i] = cast #wrap(u8, bits >> (40 - i * 8))
        }
    }
}
