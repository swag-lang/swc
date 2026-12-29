#global #[Swag.StrictSafety]
#global namespace SoftGpu.Image
#global internal

using Core

// BC1 to BC5 blocks.

// Expands a 5-bit or 6-bit channel to eight bits by repeating its high bits.
func expand5(value: u32)->u32 => (value << 3) | (value >> 2)

func expand6(value: u32)->u32 => (value << 2) | (value >> 4)

// Decodes the BC1 color part of a block, with alpha one or, for a transparent texel, zero.
//
// The block holds two 5:6:5 endpoints and sixteen two-bit selectors. With the first endpoint
// above the second as 16-bit numbers, or `opaqueOnly`, the other two palette entries are the
// thirds `(2a + b) / 3` and `(a + 2b) / 3`; otherwise the third is the average `(a + b) / 2` and
// the fourth is transparent black. Divisions are integer divisions of the 8-bit values.
func decodeBc1Color(block: [..] const u8, srgb, opaqueOnly: bool, texels: [..] Math.Vector4)
{
    let end0 = cast(u32, Slice.loadAt!{u16}(block))
    let end1 = cast(u32, Slice.loadAt!{u16}(block, 2))
    var red:   [4] u32
    var green: [4] u32
    var blue:  [4] u32
    var alpha: [4] u32 = [255, 255, 255, 255]
    red[0]   = expand5(end0 >> 11)
    green[0] = expand6((end0 >> 5) & 63)
    blue[0]  = expand5(end0 & 31)
    red[1]   = expand5(end1 >> 11)
    green[1] = expand6((end1 >> 5) & 63)
    blue[1]  = expand5(end1 & 31)
    if end0 > end1 or opaqueOnly
    {
        red[2]   = (2 * red[0] + red[1]) / 3
        green[2] = (2 * green[0] + green[1]) / 3
        blue[2]  = (2 * blue[0] + blue[1]) / 3
        red[3]   = (red[0] + 2 * red[1]) / 3
        green[3] = (green[0] + 2 * green[1]) / 3
        blue[3]  = (blue[0] + 2 * blue[1]) / 3
    }
    else
    {
        red[2]   = (red[0] + red[1]) / 2
        green[2] = (green[0] + green[1]) / 2
        blue[2]  = (blue[0] + blue[1]) / 2
        alpha[3] = 0
    }

    var selectors = Slice.loadAt!{u32}(block, 4)
    for index in 16
    {
        let choice = selectors & 3
        selectors >>= 2
        put8(texels, index, red[choice], green[choice], blue[choice], alpha[choice], srgb)
    }
}

// Decodes the eight-bit interpolated channel of BC3, BC4 and BC5 into sixteen values from zero to 255.
//
// The block holds two endpoints and sixteen three-bit selectors. With the first endpoint above the
// second there are six interpolated values, as `(k * a + (7 - k) * b) / 7` floor-divided; otherwise
// four, as fifths, followed by zero and 255.
func decodeBc4Channel(block: [..] const u8, values: [..] u32)
{
    let end0 = cast(u32, block[0])
    let end1 = cast(u32, block[1])
    var palette: [8] u32
    palette[0] = end0
    palette[1] = end1
    if end0 > end1
    {
        for step in 1_u32 to 6
        {
            palette[step + 1] = ((7 - step) * end0 + step * end1) / 7
        }
    }
    else
    {
        for step in 1_u32 to 4
        {
            palette[step + 1] = ((5 - step) * end0 + step * end1) / 5
        }

        palette[6] = 0
        palette[7] = 255
    }

    // Selectors are 48 bits starting at the third byte, the first texel in the lowest bits.
    let low  = Slice.loadAt!{u32}(block, 2)
    let high = cast(u32, Slice.loadAt!{u16}(block, 6))
    for index in 16
    {
        let bit = cast(u32, index) * 3
        var selector: u32
        if bit < 30
        {
            selector = (low >> bit) & 7
        }
        else if bit == 30
        {
            selector = ((low >> 30) | (high << 2)) & 7
        }
        else
        {
            selector = (high >> (bit - 32)) & 7
        }

        values[index] = palette[selector]
    }
}

func decodeBc1(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    decodeBc1Color(block, srgb, false, texels)
}

// BC2: sixteen four-bit alpha values, then BC1 color that always uses the four-color palette.
func decodeBc2(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    decodeBc1Color(block[8 until 16], srgb, true, texels)
    for index in 16
    {
        let byte   = cast(u32, block[index / 2])
        let nibble = (index & 1) == 0 ? byte & 15 : byte >> 4
        texels[index].w = cast(f32, nibble * 17) / 255
    }
}

// BC3: BC4-style alpha, then BC1 color that always uses the four-color palette.
func decodeBc3(block: [..] const u8, srgb: bool, texels: [..] Math.Vector4)
{
    var alpha: [16] u32
    decodeBc4Channel(block, alpha)
    decodeBc1Color(block[8 until 16], srgb, true, texels)
    for index in 16
    {
        texels[index].w = cast(f32, alpha[index]) / 255
    }
}

// BC4: one unsigned channel read as red; green and blue are zero and alpha one.
func decodeBc4(block: [..] const u8, texels: [..] Math.Vector4)
{
    var red: [16] u32
    decodeBc4Channel(block, red)
    for index in 16
    {
        texels[index] = {cast(f32, red[index]) / 255, 0, 0, 1}
    }
}

// BC5: two BC4 channels read as red and green.
func decodeBc5(block: [..] const u8, texels: [..] Math.Vector4)
{
    var red:   [16] u32
    var green: [16] u32
    decodeBc4Channel(block, red)
    decodeBc4Channel(block[8 until 16], green)
    for index in 16
    {
        texels[index] = {cast(f32, red[index]) / 255, cast(f32, green[index]) / 255, 0, 1}
    }
}
