//! Format: opaque BC1 block compression.

#global namespace TextureBlocks

using Core, Core.Math

private struct Bc1Fit
{
    endpoints: u32
    indices:   u32
    error:     f32
}

#[Swag.Inline]
private func bc1Rgb(pixel: u32)->Vector3
{
    return {cast(f32, pixel & 255), cast(f32, (pixel >> 8) & 255), cast(f32, (pixel >> 16) & 255)}
}

private func bc1Code(color: Vector3)->u32
{
    let red   = cast(u32, Math.round(Math.clamp(color.x, 0, 255) * (31_f32 / 255)))
    let green = cast(u32, Math.round(Math.clamp(color.y, 0, 255) * (63_f32 / 255)))
    let blue  = cast(u32, Math.round(Math.clamp(color.z, 0, 255) * (31_f32 / 255)))
    return (red << 11) | (green << 5) | blue
}

private func fitBc1(colors: [..] const Vector3, low, high: Vector3)->Bc1Fit
{
    let a = bc1Code(low)
    let b = bc1Code(high)
    var result: #returntype
    result.endpoints = Math.max(a, b) | (Math.min(a, b) << 16)
    let bytes   = Core.BIG_ENDIAN ? Swag.byteSwap(result.endpoints) : result.endpoints
    let palette = colorPalette(cast([*] const u8, ref bytes), true)
    var decoded: [4] Vector3
    for index in 4
    {
        decoded[index] = bc1Rgb(palette[index])
    }

    // With equal endpoints, select endpoint zero and leave the transparent index unused.
    for color, texel in colors
    {
        var index = 0_u32
        var error = (color - decoded[0]).lengthSquared()
        if a != b
        {
            for i in 1 until 4
            {
                let distance = (color - decoded[i]).lengthSquared()
                if distance < error
                {
                    error = distance
                    index = cast(u32, i)
                }
            }
        }

        result.error   += error
        result.indices |= index << (texel * 2)
    }

    return result
}

// Seeds two RGB565 endpoints with a farthest pair, then refits them to the selected palette
// indices by least squares. The block always decodes with opaque alpha.
func encodeBc1Block(pixels: [16] u32, target: [*] u8)
{
    // Equal RGB endpoints always select index zero. Alpha is ignored for opaque BC1.
    var differences = 0_u32
    for pixel in pixels
    {
        differences |= pixel ^ pixels[0]
    }

    if (differences & 0xFFFFFF) == 0
    {
        let code = bc1Code(bc1Rgb(pixels[0]))
        for byte in 2
        {
            target[byte]     = cast(u8, (code >> (byte * 8)) & 255)
            target[byte + 2] = target[byte]
        }

        Memory.set(target + 4, 0, 4)
        return
    }

    var colors: [16] Vector3
    for pixel, texel in pixels
    {
        colors[texel] = bc1Rgb(pixel)
    }

    var first, second = colors[0]
    for 2
    {
        var farthest = 0_f32
        for color in colors
        {
            let distance = (color - first).lengthSquared()
            if distance > farthest
            {
                farthest = distance
                second   = color
            }
        }

        swap(ref first, ref second)
    }

    var best = fitBc1(colors, first, second)
    if best.error and first != second
    {
        const FirstWeights: [4] f32 = [3, 0, 2, 1]
        var aa, ab, bb: f32
        var ax, bx:     Vector3
        for color, texel in colors
        {
            let a = FirstWeights[(best.indices >> (texel * 2)) & 3]
            let b = 3 - a
            aa += a * a
            ab += a * b
            bb += b * b
            ax += color * a
            bx += color * b
        }

        let determinant = aa * bb - ab * ab
        if determinant > 0
        {
            let refined = fitBc1(colors, (ax * bb - bx * ab) * (3 / determinant), (bx * aa - ax * ab) * (3 / determinant))
            if refined.error < best.error
            {
                best = refined
            }
        }
    }

    for byte in 4
    {
        let shift = byte * 8
        target[byte]     = cast(u8, (best.endpoints >> shift) & 0xFF)
        target[byte + 4] = cast(u8, (best.indices >> shift) & 0xFF)
    }
}
