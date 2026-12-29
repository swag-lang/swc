#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// ETC2 RGB and EAC alpha blocks.
//
// Texels of a block are numbered column by column: texel `p = x * 4 + y`. The 64 bits of a color
// block are read as bytes `b0` to `b7`, the most significant bits first.

// The two intensity modifiers of each of the eight table codewords; the other two are their negatives.
const Etc2Modifiers: [8] [2] s32 = [[2, 8], [5, 17], [9, 29], [13, 42], [18, 60], [24, 80], [33, 106], [47, 183]]

// The distances of the T and H modes.
const Etc2Distances: [8] s32 = [3, 6, 11, 16, 23, 32, 41, 64]

// Modifiers of the EAC alpha table codewords, indexed by selector.
const EacModifiers: [16] [8] s32 = [
    [-3, -6, -9, -15, 2, 5, 8, 14], [-3, -7, -10, -13, 2, 6, 9, 12],
    [-2, -5, -8, -13, 1, 4, 7, 12], [-2, -4, -6, -13, 1, 3, 5, 12],
    [-3, -6, -8, -12, 2, 5, 7, 11], [-3, -7, -9, -11, 2, 6, 8, 10],
    [-4, -7, -8, -11, 3, 6, 7, 10], [-3, -5, -8, -11, 2, 4, 7, 10],
    [-2, -6, -8, -10, 1, 5, 7, 9], [-2, -5, -8, -10, 1, 4, 7, 9],
    [-2, -4, -8, -10, 1, 3, 7, 9], [-2, -5, -7, -10, 1, 4, 6, 9],
    [-3, -4, -7, -10, 2, 3, 6, 9], [-1, -2, -3, -10, 0, 1, 2, 9],
    [-4, -6, -8, -9, 3, 5, 7, 8], [-3, -5, -7, -9, 2, 4, 6, 8]]

func clamp255(value: s32)->u32 => cast(u32, Math.clamp(value, 0, 255))

// Returns `value` as a signed 3-bit number.
func signExtend3(value: u32)->s32 => value >= 4 ? cast(s32, value) - 8 : cast(s32, value)

// Decodes the color of an ETC2 block into eight-bit RGB, one entry of `red`, `green` and `blue` per texel
// of the row-by-row output.
func decodeEtc2Colors(block: [..] const u8, red, green, blue: [..] u32)
{
    let b0  = cast(u32, block[0])
    let b1  = cast(u32, block[1])
    let b2  = cast(u32, block[2])
    let b3  = cast(u32, block[3])
    let lsb = (cast(u32, block[6]) << 8) | cast(u32, block[7])
    let msb = (cast(u32, block[4]) << 8) | cast(u32, block[5])
    let differential = (b3 & 2) != 0

    // Base colors of the two sub-blocks and the mode decided by the differential endpoints.
    var base: [2] [3] u32
    var mode = 0     // 0 individual or differential, 1 T, 2 H, 3 planar
    if differential
    {
        let r   = b0 >> 3
        let g   = b1 >> 3
        let b   = b2 >> 3
        let r2  = cast(s32, r) + signExtend3(b0 & 7)
        let g2  = cast(s32, g) + signExtend3(b1 & 7)
        let b2c = cast(s32, b) + signExtend3(b2 & 7)
        if r2 < 0 or r2 > 31
        {
            mode = 1
        }
        else if g2 < 0 or g2 > 31
        {
            mode = 2
        }
        else if b2c < 0 or b2c > 31
        {
            mode = 3
        }
        else
        {
            base[0][0] = expand5(r)
            base[0][1] = expand5(g)
            base[0][2] = expand5(b)
            base[1][0] = expand5(cast(u32, r2))
            base[1][1] = expand5(cast(u32, g2))
            base[1][2] = expand5(cast(u32, b2c))
        }
    }
    else
    {
        base[0][0] = (b0 >> 4) * 17
        base[1][0] = (b0 & 15) * 17
        base[0][1] = (b1 >> 4) * 17
        base[1][1] = (b1 & 15) * 17
        base[0][2] = (b2 >> 4) * 17
        base[1][2] = (b2 & 15) * 17
    }

    if mode == 0
    {
        let flip   = (b3 & 1) != 0
        let table0 = Etc2Modifiers[b3 >> 5]
        let table1 = Etc2Modifiers[(b3 >> 2) & 7]
        for y in 4
        {
            for x in 4
            {
                let pixel    = x * 4 + y
                let second   = flip ? y >= 2 : x >= 2
                let table    = second ? table1 : table0
                let index    = (((msb >> pixel) & 1) << 1) | ((lsb >> pixel) & 1)
                var modifier = table[index & 1]
                if index >= 2
                {
                    modifier = -modifier
                }

                let color = base[second ? 1 : 0]
                red[y * 4 + x]   = clamp255(cast(s32, color[0]) + modifier)
                green[y * 4 + x] = clamp255(cast(s32, color[1]) + modifier)
                blue[y * 4 + x]  = clamp255(cast(s32, color[2]) + modifier)
            }
        }

        return
    }

    if mode == 3
    {
        // Planar: three 6:7:6 corner colors, interpolated across the block.
        var origin: [3] s32 = [
            cast(s32, (b0 >> 1) & 63),
            cast(s32, ((b0 & 1) << 6) | ((b1 >> 1) & 63)),
            cast(s32, ((b1 & 1) << 5) | (b2 & 24) | ((b2 & 3) << 1) | (b3 >> 7))]
        var horizontal: [3] s32 = [
            cast(s32, (((b3 >> 2) & 31) << 1) | (b3 & 1)),
            cast(s32, (cast(u32, block[4]) >> 1) & 127),
            cast(s32, ((cast(u32, block[4]) & 1) << 5) | (cast(u32, block[5]) >> 3))]
        var vertical: [3] s32 = [
            cast(s32, ((cast(u32, block[5]) & 7) << 3) | (cast(u32, block[6]) >> 5)),
            cast(s32, ((cast(u32, block[6]) & 31) << 2) | (cast(u32, block[7]) >> 6)),
            cast(s32, cast(u32, block[7]) & 63)]
        origin[0]     = (origin[0] << 2) | (origin[0] >> 4)
        origin[1]     = (origin[1] << 1) | (origin[1] >> 6)
        origin[2]     = (origin[2] << 2) | (origin[2] >> 4)
        horizontal[0] = (horizontal[0] << 2) | (horizontal[0] >> 4)
        horizontal[1] = (horizontal[1] << 1) | (horizontal[1] >> 6)
        horizontal[2] = (horizontal[2] << 2) | (horizontal[2] >> 4)
        vertical[0]   = (vertical[0] << 2) | (vertical[0] >> 4)
        vertical[1]   = (vertical[1] << 1) | (vertical[1] >> 6)
        vertical[2]   = (vertical[2] << 2) | (vertical[2] >> 4)
        for y in 4
        {
            for x in 4
            {
                let sx = cast(s32, x)
                let sy = cast(s32, y)
                red[y * 4 + x]   = clamp255((sx * (horizontal[0] - origin[0]) + sy * (vertical[0] - origin[0]) + 4 * origin[0] + 2) >> 2)
                green[y * 4 + x] = clamp255((sx * (horizontal[1] - origin[1]) + sy * (vertical[1] - origin[1]) + 4 * origin[1] + 2) >> 2)
                blue[y * 4 + x]  = clamp255((sx * (horizontal[2] - origin[2]) + sy * (vertical[2] - origin[2]) + 4 * origin[2] + 2) >> 2)
            }
        }

        return
    }

    // T and H modes paint each texel with one of four colors chosen by its two selector bits.
    var paint: [4] [3] s32
    if mode == 1
    {
        let r0 = (((b0 >> 3) & 3) << 2) | (b0 & 3)
        base[0][0] = r0 * 17
        base[0][1] = (b1 >> 4) * 17
        base[0][2] = (b1 & 15) * 17
        base[1][0] = (b2 >> 4) * 17
        base[1][1] = (b2 & 15) * 17
        base[1][2] = (b3 >> 4) * 17
        let distance = Etc2Distances[(((b3 >> 2) & 3) << 1) | (b3 & 1)]
        for channel in 3
        {
            paint[0][channel] = cast(s32, base[0][channel])
            paint[1][channel] = cast(s32, base[1][channel]) + distance
            paint[2][channel] = cast(s32, base[1][channel])
            paint[3][channel] = cast(s32, base[1][channel]) - distance
        }
    }
    else
    {
        let r0  = (b0 >> 3) & 15
        let g0  = ((b0 & 7) << 1) | ((b1 >> 4) & 1)
        let b0c = (b1 & 8) | ((b1 & 3) << 1) | (b2 >> 7)
        let r1  = (b2 >> 3) & 15
        let g1  = ((b2 & 7) << 1) | (b3 >> 7)
        let b1c = (b3 >> 3) & 15
        base[0][0] = r0 * 17
        base[0][1] = g0 * 17
        base[0][2] = b0c * 17
        base[1][0] = r1 * 17
        base[1][1] = g1 * 17
        base[1][2] = b1c * 17

        // The low bit of the distance index comes from the ordering of the two 12-bit colors.
        var index  = (b3 & 4) | ((b3 << 1) & 2)
        let first  = (r0 << 8) | (g0 << 4) | b0c
        let second = (r1 << 8) | (g1 << 4) | b1c
        if first >= second
        {
            index += 1
        }

        let distance = Etc2Distances[index]
        for channel in 3
        {
            paint[0][channel] = cast(s32, base[0][channel]) + distance
            paint[1][channel] = cast(s32, base[0][channel]) - distance
            paint[2][channel] = cast(s32, base[1][channel]) + distance
            paint[3][channel] = cast(s32, base[1][channel]) - distance
        }
    }

    for y in 4
    {
        for x in 4
        {
            let pixel  = x * 4 + y
            let choice = cast(u32, (((msb >> pixel) & 1) << 1) | ((lsb >> pixel) & 1))
            red[y * 4 + x]   = clamp255(paint[choice][0])
            green[y * 4 + x] = clamp255(paint[choice][1])
            blue[y * 4 + x]  = clamp255(paint[choice][2])
        }
    }
}

// Decodes an ETC2 RGB block; every texel is opaque.
func decodeEtc2Rgb(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    var red:   [16] u32
    var green: [16] u32
    var blue:  [16] u32
    decodeEtc2Colors(block, red, green, blue)
    for index in 16
    {
        put8(texels, index, red[index], green[index], blue[index], 255, srgb)
    }
}

// Decodes an ETC2 RGBA block: an EAC alpha block of eight bytes, then the RGB block.
//
// The alpha block holds a base value, a multiplier and a table codeword in its first two bytes and
// sixteen three-bit selectors, texel zero in the highest bits. Alpha is the base plus the table
// modifier times the multiplier, clamped to zero to 255; a multiplier of zero gives the base.
func decodeEtc2Rgba(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    var red:   [16] u32
    var green: [16] u32
    var blue:  [16] u32
    decodeEtc2Colors(block[8 until 16], red, green, blue)

    let base       = cast(s32, block[0])
    let multiplier = cast(s32, block[1] >> 4)
    let table      = EacModifiers[block[1] & 15]
    let high       = (cast(u32, block[2]) << 24) |
                     (cast(u32, block[3]) << 16) |
                     (cast(u32, block[4]) << 8) |
                     cast(u32, block[5])
    let low = (cast(u32, block[6]) << 8) | cast(u32, block[7])
    for y in 4
    {
        for x in 4
        {
            // Texel `p` has its selector at bit `45 - 3 p` of the 48-bit string.
            let pixel = x * 4 + y
            let shift = 45 - 3 * pixel
            var selector: u32
            if shift >= 16
            {
                selector = (high >> (shift - 16)) & 7
            }
            else if shift > 13
            {
                selector = ((high << (16 - shift)) | (low >> shift)) & 7
            }
            else
            {
                selector = (low >> shift) & 7
            }

            let alpha = clamp255(base + multiplier * table[selector])
            put8(texels, y * 4 + x, red[y * 4 + x], green[y * 4 + x], blue[y * 4 + x], alpha, srgb)
        }
    }
}
