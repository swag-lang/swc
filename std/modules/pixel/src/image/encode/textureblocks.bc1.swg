#global #[Swag.StrictSafety]

//! Format: opaque BC1 block compression.

#global namespace TextureBlocks

using Core, Core.Math

private struct Bc1Fit
{
    endpoints: u32
    indices:   u32
    error:     f32
}

struct Bc1Error
{
    maxChannelError: u8
    squaredError:    u64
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
    let palette = colorPalette(Slice.asBytes(Slice.ofValue(ref bytes)), true)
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
func encodeBc1Block!{MEASURE: bool}(pixels: [16] u32, target: [..] u8, error: *Bc1Error, width, height: u64)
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

        Slice.clear(target[4 until 8])
        #static if MEASURE
        {
            let delta   = bc1Rgb(pixels[0]) - bc1Rgb(colorPalette(target, false)[0])
            let maximum = Math.max(Math.abs(delta.x), Math.max(Math.abs(delta.y), Math.abs(delta.z)))
            error.maxChannelError = Math.max(error.maxChannelError, cast(u8, maximum))
            error.squaredError    += cast(u64, delta.lengthSquared()) * width * height
        }

        return
    }

    var colors: [16] Vector3
    for pixel, texel in pixels
    {
        colors[texel] = bc1Rgb(pixel)
    }

    var first, second = colors[0]
    for _ in 2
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

    #static if MEASURE
    {
        measureBc1Block(pixels, target, best.indices, error, width, height)
    }
}

// Measure the colors represented by the stored block over its visible texels.
private func measureBc1Block(pixels: [..] const u32, target: [..] const u8, indices: u32, error: *Bc1Error, width, height: u64)
{
    const Columns = cast(Simd.U32x4, [0_u32, 1, 2, 3])
    const RgbMask = cast #bit(Simd.U8x16, Simd.splat(0xFFFFFF_u32))
    let mask    = RgbMask & cast #bit(Simd.U8x16, Columns < Simd.splat(cast(u32, width)))
    let palette = cast #bit(Simd.U8x16, colorPalette(target, false))
    var maximum: Simd.U8x16
    var squares: Simd.S32x4
    for row in height
    {
        let source = cast #bit(Simd.U8x16, Slice.loadAt!{Simd.U32x4}(pixels, row * 4))
        let colors = Simd.shuffle(palette, ColorRowShuffles[(indices >> (row * 8)) & 255])
        let delta  = (Simd.subSaturating(source, colors) | Simd.subSaturating(colors, source)) & mask
        maximum = Swag.max(maximum, delta)
        let low  = cast #bit(Simd.S16x8, Simd.widenLow(delta))
        let high = cast #bit(Simd.S16x8, Simd.widenHigh(delta))
        squares += Simd.mulAddPairs(low, low) + Simd.mulAddPairs(high, high)
    }

    error.maxChannelError = Math.max(error.maxChannelError, Simd.maximum(maximum))
    error.squaredError    += cast(u64, Simd.sum(squares))
}
