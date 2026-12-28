//! Format: ETC2 and EAC block decompression for KTX2.
//! Supported: ETC2 RGB8 blocks, with the ETC1 individual and differential modes and the ETC2 T, H, and
//!            planar modes, their punch-through alpha variant, and ETC2 RGBA8 blocks whose 8-bit EAC alpha
//!            block precedes the color block.
//! Role: This file reconstructs the sixteen texels of one ETC2 color block and its EAC alpha block.
//
#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math

// Intensity modifiers of the eight ETC1 tables, indexed by the two-bit texel selector.
private const Etc1Modifiers: [8, 4] s32 = [
    [2, 8, -2, -8],
    [5, 17, -5, -17],
    [9, 29, -9, -29],
    [13, 42, -13, -42],
    [18, 60, -18, -60],
    [24, 80, -24, -80],
    [33, 106, -33, -106],
    [47, 183, -47, -183]]

// Distances between the paint colors of the T and H modes.
private const Etc2Distances: [8] s32 = [3, 6, 11, 16, 23, 32, 41, 64]

// Alpha modifiers of the sixteen EAC tables, indexed by the three-bit texel selector.
const EacModifiers: [16, 8] s32 = [
    [-3, -6, -9, -15, 2, 5, 8, 14],
    [-3, -7, -10, -13, 2, 6, 9, 12],
    [-2, -5, -8, -13, 1, 4, 7, 12],
    [-2, -4, -6, -13, 1, 3, 5, 12],
    [-3, -6, -8, -12, 2, 5, 7, 11],
    [-3, -7, -9, -11, 2, 6, 8, 10],
    [-4, -7, -8, -11, 3, 6, 7, 10],
    [-3, -5, -8, -11, 2, 4, 7, 10],
    [-2, -6, -8, -10, 1, 5, 7, 9],
    [-2, -5, -8, -10, 1, 4, 7, 9],
    [-2, -4, -8, -10, 1, 3, 7, 9],
    [-2, -5, -7, -10, 1, 4, 6, 9],
    [-3, -4, -7, -10, 2, 3, 6, 9],
    [-1, -2, -3, -10, 0, 1, 2, 9],
    [-4, -6, -8, -9, 3, 5, 7, 8],
    [-3, -5, -7, -9, 2, 4, 6, 8]]

private func packEtcColor(red, green, blue: s32)->u32
{
    return cast(u32, Math.clamp(red, 0, 255)) |
           (cast(u32, Math.clamp(green, 0, 255)) << 8) |
           (cast(u32, Math.clamp(blue, 0, 255)) << 16) |
           0xFF000000
}

// Adds `offset` to each channel of an opaque packed color, clamping to 0..255.
private func offsetEtcColor(color: u32, offset: s32)->u32
{
    return packEtcColor(cast(s32, color & 255) + offset, cast(s32, (color >> 8) & 255) + offset, cast(s32, (color >> 16) & 255) + offset)
}

#[Swag.Inline]
private func extendEtc4(value: u32)->s32 => cast(s32, value * 17)

#[Swag.Inline]
private func extendEtc5(value: u32)->s32 => cast(s32, (value << 3) | (value >> 2))

#[Swag.Inline]
private func extendEtc6(value: u32)->s32 => cast(s32, (value << 2) | (value >> 4))

#[Swag.Inline]
private func extendEtc7(value: u32)->s32 => cast(s32, (value << 1) | (value >> 6))

// Sign-extends a three-bit differential offset.
#[Swag.Inline]
private func etcDelta(value: u32)->s32 => cast(s32, value & 7) - cast(s32, (value & 4) << 1)

// Returns the two-bit selector of texel (`x`, `y`). Texels run down each column, and the high
// selector bits sit sixteen places above the low ones.
#[Swag.Inline]
private func etcSelector(selectors, x, y: u32)->u32
{
    let texel = x * 4 + y
    return (((selectors >> (texel + 16)) & 1) << 1) | ((selectors >> texel) & 1)
}

// Paints the two ETC1 sub-blocks, side by side or stacked when the flip bit is set.
// A punched block uses its base colors for the first selector.
private func paintEtc1(pixels: *[16] u32, selectors: u32, firstBase, secondBase: u32, control: u32, punched: bool)
{
    let stacked     = (control & 1) != 0
    let firstTable  = (control >> 5) & 7
    let secondTable = (control >> 2) & 7
    for y in 4_u32
    {
        for x in 4_u32
        {
            let second   = stacked ? y >= 2 : x >= 2
            let base     = second ? secondBase : firstBase
            let selector = etcSelector(selectors, x, y)
            let modifier = punched and not selector ? 0 : Etc1Modifiers[second ? secondTable : firstTable, selector]
            (deref pixels)[y * 4 + x] = offsetEtcColor(base, modifier)
        }
    }
}

// Paints each texel with the color its selector picks among four.
private func paintEtc2Colors(pixels: *[16] u32, selectors: u32, colors: [4] u32)
{
    for y in 4_u32
    {
        for x in 4_u32
        {
            (deref pixels)[y * 4 + x] = colors[etcSelector(selectors, x, y)]
        }
    }
}

// Widens the eight bytes of an ETC2 color block, most significant first.
private func etcBytes(source: [..] const u8)->[8] u32
{
    var result: #returntype
    for index in 8
    {
        result[index] = source[index]
    }

    return result
}

// T mode: one isolated color, and three colors spread around the second one.
private func decodeEtc2TMode(b: [8] u32, selectors: u32, pixels: *[16] u32)
{
    let first    = packEtcColor(extendEtc4(((b[0] >> 1) & 0xC) | (b[0] & 3)), extendEtc4(b[1] >> 4), extendEtc4(b[1] & 15))
    let second   = packEtcColor(extendEtc4(b[2] >> 4), extendEtc4(b[2] & 15), extendEtc4(b[3] >> 4))
    let distance = Etc2Distances[((b[3] >> 1) & 6) | (b[3] & 1)]
    paintEtc2Colors(pixels, selectors, [first, offsetEtcColor(second, distance), second, offsetEtcColor(second, -distance)])
}

// H mode: two colors, each spread both ways. Their order gives the lowest bit of the distance index.
private func decodeEtc2HMode(b: [8] u32, selectors: u32, pixels: *[16] u32)
{
    let red1     = (b[0] >> 3) & 15
    let green1   = ((b[0] & 7) << 1) | ((b[1] >> 4) & 1)
    let blue1    = (b[1] & 8) | ((b[1] & 3) << 1) | (b[2] >> 7)
    let red2     = (b[2] >> 3) & 15
    let green2   = ((b[2] & 7) << 1) | (b[3] >> 7)
    let blue2    = (b[3] >> 3) & 15
    let ordered  = ((red1 << 8) | (green1 << 4) | blue1) >= ((red2 << 8) | (green2 << 4) | blue2)
    let first    = packEtcColor(extendEtc4(red1), extendEtc4(green1), extendEtc4(blue1))
    let second   = packEtcColor(extendEtc4(red2), extendEtc4(green2), extendEtc4(blue2))
    let distance = Etc2Distances[(b[3] & 4) | ((b[3] & 1) << 1) | (ordered ? 1 : 0)]
    paintEtc2Colors(pixels,
                    selectors,
                    [offsetEtcColor(first, distance), offsetEtcColor(first, -distance), offsetEtcColor(second, distance), offsetEtcColor(second, -distance)])
}

// Planar mode: colors at the origin, one texel past the right edge, and one texel past the
// bottom edge define a gradient.
private func decodeEtc2Planar(b: [8] u32, pixels: *[16] u32)
{
    let originRed       = extendEtc6((b[0] >> 1) & 0x3F)
    let originGreen     = extendEtc7(((b[0] & 1) << 6) | ((b[1] >> 1) & 0x3F))
    let originBlue      = extendEtc6(((b[1] & 1) << 5) | (b[2] & 0x18) | ((b[2] & 3) << 1) | (b[3] >> 7))
    let horizontalRed   = extendEtc6(((b[3] >> 1) & 0x3E) | (b[3] & 1))
    let horizontalGreen = extendEtc7(b[4] >> 1)
    let horizontalBlue  = extendEtc6(((b[4] & 1) << 5) | (b[5] >> 3))
    let verticalRed     = extendEtc6(((b[5] & 7) << 3) | (b[6] >> 5))
    let verticalGreen   = extendEtc7(((b[6] & 0x1F) << 2) | (b[7] >> 6))
    let verticalBlue    = extendEtc6(b[7] & 0x3F)

    func gradient(origin, horizontal, vertical, x, y: s32)->s32
    {
        return (x * (horizontal - origin) + y * (vertical - origin) + 4 * origin + 2) >> 2
    }

    for y in 4_s32
    {
        for x in 4_s32
        {
            let red   = gradient(originRed, horizontalRed, verticalRed, x, y)
            let green = gradient(originGreen, horizontalGreen, verticalGreen, x, y)
            let blue  = gradient(originBlue, horizontalBlue, verticalBlue, x, y)
            (deref pixels)[y * 4 + x] = packEtcColor(red, green, blue)
        }
    }
}

// Decodes one ETC2 RGB8 block to sixteen opaque RGBA8 texels, row by row with red in the low byte.
//
// A differential block whose second base color leaves the 5-bit range selects the T mode for red,
// the H mode for green, or the planar mode for blue.
//
// With `PunchThrough`, every block is differential, and its mode bit tells instead whether the
// block is opaque. The third selector of any other block is transparent black.
#[Swag.NoInline]
func decodeEtc2Block!{PunchThrough: bool = false}(source: [..] const u8, pixels: *[16] u32)
{
    decodeEtc2ColorBlock!{PunchThrough}(etcBytes(source), Math.readBigEndian!{u32}(source, 4), pixels)
}

func decodeEtc2ColorBlock!{PunchThrough: bool}(b: [8] u32, selectors: u32, pixels: *[16] u32)
{
    let marked = (b[3] & 2) != 0
    if not PunchThrough and not marked
    {
        // Individual mode: two 4-bit base colors.
        let first  = packEtcColor(extendEtc4(b[0] >> 4), extendEtc4(b[1] >> 4), extendEtc4(b[2] >> 4))
        let second = packEtcColor(extendEtc4(b[0] & 15), extendEtc4(b[1] & 15), extendEtc4(b[2] & 15))
        paintEtc1(pixels, selectors, first, second, b[3], false)
        return
    }

    // Differential mode: a 5-bit base color and a 3-bit signed offset to the second one.
    let red    = b[0] >> 3
    let green  = b[1] >> 3
    let blue   = b[2] >> 3
    let red2   = cast(s32, red) + etcDelta(b[0])
    let green2 = cast(s32, green) + etcDelta(b[1])
    let blue2  = cast(s32, blue) + etcDelta(b[2])
    if red2 < 0 or red2 > 31
    {
        decodeEtc2TMode(b, selectors, pixels)
    }
    else if green2 < 0 or green2 > 31
    {
        decodeEtc2HMode(b, selectors, pixels)
    }
    else if blue2 < 0 or blue2 > 31
    {
        decodeEtc2Planar(b, pixels)
        return
    }
    else
    {
        let first  = packEtcColor(extendEtc5(red), extendEtc5(green), extendEtc5(blue))
        let second = packEtcColor(extendEtc5(cast(u32, red2)), extendEtc5(cast(u32, green2)), extendEtc5(cast(u32, blue2)))
        paintEtc1(pixels, selectors, first, second, b[3], PunchThrough and not marked)
    }

    #static if PunchThrough
    {
        if marked
        {
            return
        }

        for y in 4_u32
        {
            for x in 4_u32 where etcSelector(selectors, x, y) == 2
            {
                (deref pixels)[y * 4 + x] = 0
            }
        }
    }
}

#[Swag.Inline]
func replaceEacAlpha(pixel: u32, base, multiplier: s32, table, selector: u32)->u32
{
    let alpha = cast(u32, Math.clamp(base + EacModifiers[table, selector] * multiplier, 0, 255))
    return (pixel & 0x00FFFFFF) | (alpha << 24)
}

// Replaces the alpha byte of sixteen RGBA8 texels with the samples of an 8-bit EAC block.
//
// The 48 selector bits are big-endian, three per texel, with texels running down each column
// from the most significant end. A zero multiplier gives every texel the base value.
#[Swag.NoInline]
func decodeEacAlpha(source: [..] const u8, pixels: *[16] u32)
{
    let base       = cast(s32, source[0])
    let multiplier = cast(s32, source[1] >> 4)
    let table      = cast(u32, source[1] & 15)
    var selectors  = 0_u64
    for index in 2 until 8
    {
        selectors = (selectors << 8) | source[index]
    }

    for x in 4_u32
    {
        for y in 4_u32
        {
            let selector = cast(u32, ((selectors >> (45 - 3 * (x * 4 + y))) & 7))
            let texel    = y * 4 + x
            (deref pixels)[texel] = replaceEacAlpha((deref pixels)[texel], base, multiplier, table, selector)
        }
    }
}
