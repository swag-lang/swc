using Core, ImageStatistics

func haarPlacementInput(width, height: s32, format: PixelFormat)->Image
{
    var image = Image.create(width, height, format)
    for i in image.pixels.count / 4
    {
        let x = i % cast(u64, width)
        let y = i / cast(u64, width)
        let at = i * 4
        image.pixels[at]     = cast #wrap(u8, 41 * x + 23 * y + 93)
        image.pixels[at + 1] = cast #wrap(u8, 173 * x + 53 * y + 7)
        image.pixels[at + 2] = cast #wrap(u8, 29 * x + 113 * y + 199)
        image.pixels[at + 3] = cast #wrap(u8, 61 * x + 181 * y)
    }
    return image
}

func assertHaarPlacement(actual, native: *const HaarFeatures)
{
    Swag.require(actual.size == native.size and actual.levels == native.levels)
    Swag.require(actual.coefficients.count == native.coefficients.count)
    let tolerance = 0.000001 * cast(f32, native.size)
    for value, i in actual.coefficients
    {
        Swag.require(Math.abs(value - native.coefficients[i]) <= tolerance,
                     Format.toString("Haar size %, coefficient %, expected %, actual %", native.size, i, native.coefficients[i], value).toString())
    }
}
