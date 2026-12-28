#global internal

using Core

const ColorizeTestParameters: [9] struct { hue, saturation, strength: f32 } =
[
    {0.0, 0.0, 1.0},
    {0.3, 0.72, 1.0},
    {1.0, 0.93, 1.0},
    {-0.3, 1.4, 3.0},
    {0.13, 0.8, 0.33333334},
    {0.55, 0.7, 0.5},
    {0.97, 0.6, cast #bit(f32, 0x3F7FFFFF_u32)},
    {0.74, 0.2, cast #bit(f32, 0x33800000_u32)},
    {0.62, 0.53, -0.5},
]

func colorizeTestImage(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "colorize", signature: 15})
    let bytes = image.pixels.toSlice()
    for i in image.byteCount
    {
        image.pixels[i] = cast #wrap(u8, 149 * i + 37)
    }
    for i in image.byteCount / image.bytesPerPixel
    {
        let start = i * image.bytesPerPixel
        if i >= 2
        {
            break
        }
        let bright = i != 0 ? 255_u8 : 0_u8
        Slice.fill(bytes[start until start + 3], bright)
    }
    return image
}

func assertColorizeOracle(actual, input: *const Image, hue, saturation, strength: f32)
{
    let source = input.pixels.toSlice()
    let target = actual.pixels.toSlice()
    let blueFirst = input.pixelFormat == .BGRA8 or input.pixelFormat == .BGR8
    let size = cast(u64, input.bytesPerPixel)
    let h = Math.clamp(hue, 0.0, 1.0)
    let s = Math.clamp(saturation, 0.0, 1.0)
    let blend = Math.clamp(strength, 0.0, 1.0)
    Swag.require(actual.width == input.width and actual.height == input.height and
                 actual.pixelFormat == input.pixelFormat and actual.alphaMode == input.alphaMode and
                 actual.colorEncoding == input.colorEncoding and actual.metadata[0].signature == 15)

    for i in input.byteCount / size
    {
        let at = i * size
        let first = source[at]
        let green = source[at + 1]
        let third = source[at + 2]
        let minimum = Math.min(first, green, third)
        let maximum = Math.max(first, green, third)
        let lightness = (cast(s32, minimum) + cast(s32, maximum)) / 2
        let color = Color.fromHsl(h, s, cast(f32, lightness) / 255.0)
        let firstTarget = blueFirst ? color.b : color.r
        let thirdTarget = blueFirst ? color.r : color.b
        Swag.require(target[at] == cast(u8, Math.lerp(cast(f32, first), cast(f32, firstTarget), blend)))
        Swag.require(target[at + 1] == cast(u8, Math.lerp(cast(f32, green), cast(f32, color.g), blend)))
        Swag.require(target[at + 2] == cast(u8, Math.lerp(cast(f32, third), cast(f32, thirdTarget), blend)))
        if size == 4
        {
            Swag.require(target[at + 3] == source[at + 3])
        }
    }
}
