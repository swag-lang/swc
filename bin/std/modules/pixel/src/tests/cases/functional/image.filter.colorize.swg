#global if #command == Swag.CompilerCommand.Test

using Swag, Core

func checkFullStrengthColorize(pixelFormat: PixelFormat, hue, saturation: f32)
{
    const Width  = 7
    const Height = 3

    let bytesPerPixel = cast(s32, pixelFormat.bitsPerPixel() >> 3)
    let blueFirst     = pixelFormat == .BGR8 or pixelFormat == .BGRA8
    let hasAlpha      = pixelFormat.hasAlpha()
    var source: Array!{u8}
    source.resize(cast(u64, Width * Height * bytesPerPixel))

    for y in Height
    {
        for x in Width
        {
            let red   = cast(u8, (x * 37 + y * 41) & 255)
            let green = cast(u8, (x * 19 + y * 83) & 255)
            let blue  = cast(u8, (x * 97 + y * 13) & 255)
            let alpha = cast(u8, (x * 23 + y * 31 + 47) & 255)
            let pixel = source.storage() + cast(u64, ((y * Width + x) * bytesPerPixel))
            pixel[0] = blueFirst ? blue : red
            pixel[1] = green
            pixel[2] = blueFirst ? red : blue
            if hasAlpha
            {
                pixel[3] = alpha
            }
        }
    }

    var image = Image.create(Width, Height, pixelFormat, Swag.makeSlice(source.storage(), source.count))
    image.colorize(hue, saturation)

    for y in Height
    {
        for x in Width
        {
            let offset    = cast(u64, ((y * Width + x) * bytesPerPixel))
            let red       = blueFirst ? source[offset + 2] : source[offset]
            let green     = source[offset + 1]
            let blue      = blueFirst ? source[offset] : source[offset + 2]
            let lowest    = Math.min(red, green, blue)
            let highest   = Math.max(red, green, blue)
            let lightness = cast(f32, ((cast(s32, lowest) + cast(s32, highest)) / 2)) / 255.0
            let expected  = Color.fromHsl(hue, saturation, lightness)
            let actual    = image.pixels.storage() + offset
            Swag.require((blueFirst ? actual[2] : actual[0]) == expected.r)
            Swag.require(actual[1] == expected.g)
            Swag.require((blueFirst ? actual[0] : actual[2]) == expected.b)
            Swag.require(not hasAlpha or actual[3] == source[offset + 3])
        }
    }
}

#test
{
    var image = makeImage(2, 1, .RGBA8, [
        240_u8, 200_u8, 200_u8, 77_u8,
        10_u8, 30_u8, 50_u8, 88_u8])
    image.colorize(0.3, 0.0, 1.0)
    assertImage(image, 2, 1, .RGBA8)

    let brightPixel = image.pixelColor(0, 0)
    Swag.require(brightPixel.a == 77)
    Swag.require(brightPixel.r > 200)
    Swag.require(brightPixel.r == brightPixel.g)
    Swag.require(brightPixel.g == brightPixel.b)

    let darkExpected = Color.fromHsl(0.3, 0.0, 30 / 255.0).withAlpha(88)
    assertPixel(image, 1, 0, darkExpected)
}

#test
{
    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    {
        checkFullStrengthColorize(format, 0.3, 0.72)
        checkFullStrengthColorize(format, 1.0, 0.0)
    }
}
