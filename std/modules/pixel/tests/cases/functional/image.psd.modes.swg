#global #[Swag.StrictSafety]
using Swag, Core

// The fixtures store these planes, so their pixels are known without a reference file.
private const Width  = 29
private const Height = 17

private func planeAt(plane: u32, x, y: s32)->s32
{
    switch plane
    {
    case 0:  return (x * 4) & 255
    case 1:  return (y * 6) & 255
    case 2:  return (x * 3 + y * 4) & 255
    case 3:  return 255 - (x + y) % 200
    default: return (x * 7 + y) & 255
    }
}

// The 16-bit planes add the column to the widened byte.
private func wordAt(plane: u32, x, y: s32)->s64 => Math.min(cast(s64, planeAt(plane, x, y)) * 257 + x, 65535)

private func loadFixture(name: string)->ImageReader => expect ImageReader.load(getTestFixturePath(name))

private func pixelAddress(image: *const Image, x, y: s32)->[..] const u8
    where result from image.pixels
{
    let at = cast(u64, image.height - y - 1) * cast(u64, image.rowStride) + cast(u64, x) * image.bytesPerPixel
    return image.pixels.toSlice()[at until image.pixels.count]
}

// Layers follow raw, PackBits, ZIP and predicted ZIP order. Each one starts at (5, 3) in the planes.
private func requireLayer(reader: *ImageReader, index: u32, format: PixelFormat)->Image
{
    let frame = ref reader.info.frames[index]
    Swag.require(frame.kind == .Layer and frame.pixelFormat == format)
    Swag.require(frame.x == 4 and frame.y == -2)
    Swag.require(frame.name.toString() == Format.toString("L% é 漢", index - 1).toString())
    let result = expect reader.read(index)
    Swag.require(result.width == Width - 9 - cast(s32, index) and result.height == Height - 7)
    return result
}

// A PSB file stores inverted CMYK inks, transparency and 64-bit sizes.
#test
{
    var reader = loadFixture("layers-cmyk8.psb")
    Swag.require(reader.info.frames.count == 5 and reader.info.frames[0].pixelFormat == .RGB8)
    for index in 1_u32 to 4
    {
        let image = requireLayer(ref reader, index, .RGBA8)
        for y in image.height
        {
            for x in image.width
            {
                let pixel = pixelAddress(image, x, y)
                let light = planeAt(3, x + 5, y + 3)
                for channel in 3_u32
                {
                    Swag.require(pixel[channel] == (planeAt(channel, x + 5, y + 3) * light + 127) / 255)
                }

                Swag.require(pixel[3] == planeAt(4, x + 5, y + 3))
            }
        }
    }
}

// Deep layers live in their own block after the layer list.
#test
{
    var floats = loadFixture("layers-rgbf32.psd")
    Swag.require(floats.info.frames.count == 5 and floats.info.frames[0].pixelFormat == .RGBF32)
    for index in 1_u32 to 4
    {
        let image = requireLayer(ref floats, index, .RGBAF32)
        for y in image.height
        {
            for x in image.width
            {
                let pixel = pixelValues!{f32}(pixelAddress(image, x, y))
                for channel in 4_u32
                {
                    let expected = cast(f32, planeAt(channel, x + 5, y + 3)) / 200 - 0.1
                    Swag.require(Math.abs(pixel[channel] - expected) < 1e-6)
                }
            }
        }
    }

    var words = loadFixture("layers-gray16.psb")
    Swag.require(words.info.frames.count == 5 and words.info.frames[0].pixelFormat == .Gray16)
    for index in 1_u32 to 4
    {
        let image = requireLayer(ref words, index, .GrayAlpha16)
        for y in image.height
        {
            for x in image.width
            {
                let pixel = pixelValues!{u16}(pixelAddress(image, x, y))
                Swag.require(pixel[0] == wordAt(0, x + 5, y + 3) and pixel[1] == wordAt(1, x + 5, y + 3))
            }
        }
    }
}

// Composites convert every color mode, with PackBits in PSB and predicted ZIP.
#test
{
    let cmyk    = expect Image.load(getTestFixturePath("composite-cmyk16.psb"))
    let indexed = expect Image.load(getTestFixturePath("composite-indexed.psb"))
    let lab     = expect Image.load(getTestFixturePath("composite-lab8.psd"))
    Swag.require(cmyk.pixelFormat == .RGBA16 and indexed.pixelFormat == .RGB8 and lab.pixelFormat == .RGB8)
    for y in Height
    {
        for x in Width
        {
            let words = pixelValues!{u16}(pixelAddress(cmyk, x, y))
            for channel in 3_u32
            {
                Swag.require(words[channel] == (wordAt(channel, x, y) * wordAt(3, x, y) + 32767) / 65535)
            }

            Swag.require(words[3] == wordAt(4, x, y))

            // The palette is an identity, an inversion and a multiple of the index.
            let index = planeAt(0, x, y)
            Swag.require(indexed.pixelColor(x, y) == Color.fromRgb(cast(u8, index), cast(u8, 255 - index), cast(u8, (index * 3) & 255)))
        }
    }

    // Lab bytes (100, 90, 135) mean L* 39.2, a* -38 and b* 7: a green whose red falls below sRGB.
    let color = lab.pixelColor(25, 15)
    Swag.require(planeAt(0, 25, 15) == 100 and planeAt(1, 25, 15) == 90 and planeAt(2, 25, 15) == 135)
    Swag.require(color.r == 0 and
                 Math.abs(cast(s32, color.g) - 108) <= 1 and
                 Math.abs(cast(s32, color.b) - 79) <= 1)
}

// A bitmap document keeps black as set bits. ImageMagick ends its PackBits rows with a no-op byte.
#test
{
    var reader = loadFixture("composite-bitmap.psd")
    let image  = expect reader.read(0)
    let layer  = expect reader.read(1)
    Swag.require(reader.info.frames.count == 2 and reader.info.frames[1].name == "L1")
    Swag.require(layer.pixelFormat == .Gray8 and Slice.equals(layer.pixels.toSlice(), image.pixels.toSlice()))
    Swag.require(image.width == Width and image.height == Height and image.pixelFormat == .Gray8)
    Swag.require(image.pixelColor(3, 0) == Color.fromRgb(255, 255, 255))
    Swag.require(image.pixelColor(3, Height - 1) == Color.fromRgb(0, 0, 0))
}
