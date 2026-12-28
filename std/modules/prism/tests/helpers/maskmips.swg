#global internal

// A repeating chart of 4x4 masks. Five eighths of the chart cover two texels,
// one eighth covers six, and one quarter is clear. Its base coverage is one eighth.
func maskMipChart()->Pixel.Image
{
    var result = Pixel.Image.create(128, 64, .RGBA8)
    let pixels = result.pixels.toSlice()
    for i in pixels.count / 4
    {
        let x = i % 128
        let y = i / 128
        let strip = x / 16
        let count = strip < 5 ? 2_u64 : strip == 5 ? 6 : 0
        pixels[i * 4]     = cast(u8, 24 + y)
        pixels[i * 4 + 1] = 170
        pixels[i * 4 + 2] = 40
        pixels[i * 4 + 3] = ((x % 4) + (y % 4) * 4) < count ? 255 : 0
    }

    return result
}
