#global #[Swag.StrictSafety]
using Swag, Core

// Every fixture stores the same 37 × 29 pattern, so its pixels are known without a reference file.
private const Width  = 37
private const Height = 29

private func patternAt(x, y: s32)->[3] s32 => [(x * 6) & 255, (y * 8) & 255, (x * 3 + y * 4) & 255]

private struct LayoutCase
{
    file:      string
    format:    PixelFormat
    tolerance: s32
    regional:  bool
}

private func loadFixture(name: string)->ImageReader =>
    expect ImageReader.load(getTestFixturePath(name))

private func requirePattern(image: Image, x, y, sourceX, sourceY, tolerance: s32)
{
    let expected = patternAt(sourceX, sourceY)
    let color    = image.pixelColor(x, y)
    let actual   = [cast(s32, color.r), cast(s32, color.g), cast(s32, color.b)]
    for channel in 3
    {
        Swag.require(Math.abs(actual[channel] - expected[channel]) <= tolerance)
    }
}

// Compressions, sample types, planes, tiles, byte orders and BigTIFF offsets reach the same picture.
#test
{
    const Cases = [
        LayoutCase{"layout-deflate-tiles-u16be.tiff", .RGB16, 0, true},
        LayoutCase{"layout-zstd-planes-u8.tiff", .RGB8, 0, true},
        LayoutCase{"layout-lzma-f32-predictor.tiff", .RGBF32, 1, true},
        LayoutCase{"layout-bigtiff-lzw-f64be.tiff", .RGBF32, 1, false},
        LayoutCase{"layout-webp-tiles.tiff", .RGB8, 0, true},
        LayoutCase{"layout-jpeg2000.tiff", .RGB8, 0, false},
        LayoutCase{"layout-jpeg-ycbcr.tiff", .BGR8, 12, false},
        LayoutCase{"layout-cmyk.tiff", .RGB8, 0, false}]

    for one in Cases
    {
        var reader = loadFixture(one.file)
        let image  = expect reader.read(0)
        Swag.require(image.width == Width and image.height == Height and image.pixelFormat == one.format)
        for y in Height
        {
            for x in Width
            {
                requirePattern(image, x, y, x, y, one.tolerance)
            }
        }

        // Regions cross block boundaries and sample the centre of each step.
        Swag.require(reader.canReadRegion(0) == one.regional)
        if one.regional
        {
            let crop = expect reader.readRegion(0, 5, 3, 30, 25)
            let half = expect reader.readRegion(0, 0, 0, Width, Height, 2)
            Swag.require(half.width == 19 and half.height == 15)
            requirePattern(crop, 0, 0, 5, 3, one.tolerance)
            requirePattern(crop, 29, 24, 34, 27, one.tolerance)
            requirePattern(half, 4, 9, 9, 19, one.tolerance)
            requirePattern(half, 18, 14, 36, 28, one.tolerance)
        }
    }
}

// The three facsimile codings of one bilevel page decode to the same pixels.
#test
{
    for name in ["layout-group3.tiff", "layout-group4.tiff", "layout-ccitt.tiff"]
    {
        var reader = loadFixture(name)
        let image  = expect reader.read(0)
        Swag.require(image.width == Width and image.height == Height)
        for y in Height
        {
            for x in Width
            {
                let white = (x * 3 + y * 4) & 8 != 0
                Swag.require(image.pixelColor(x, y).r == (white ? 255_u8 : 0_u8))
            }
        }
    }
}

// A truncated block fails instead of returning partial pixels.
#test
{
    for name in ["layout-deflate-tiles-u16be.tiff", "layout-zstd-planes-u8.tiff", "layout-lzma-f32-predictor.tiff"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        for cut in [1_u64, 8, bytes.count / 2, bytes.count - 9]
        {
            Swag.require(tiffDecodeFails(bytes.toSlice()[until bytes.count - cut]))
        }
    }
}

// Signed elevations keep their value. The display range skips the declared missing sample.
#test
{
    let path   = getTestFixturePath("samples-elevation-s16be.tiff")
    let image  = expect Image.load(path)
    let values = pixelValues!{f32}(image.pixels.toSlice())
    Swag.require(image.pixelFormat == .GrayF32 and image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let expected = y == 3 and x == 4 ? -32768 : x * 100 - y * 150 - 500
            Swag.require(values[(Height - 1 - y) * Width + x] == cast(f32, expected))
        }
    }

    var reader = expect ImageReader.load(path, {useDisplayRange: true})
    let view   = expect reader.read(0)
    let shown  = pixelValues!{f32}(view.pixels.toSlice())
    Swag.require(not reader.canReadRegion(0) and (expect ImageReader.load(path)).canReadRegion(0))
    Swag.require(shown[0] == 0 and
                 shown[(Height - 1) * Width + Width - 1] == 1 and
                 shown[(Height - 4) * Width + 4] == 0)
    var low, high: f32
    Swag.require(readDisplayRange(view.metadata.toSlice(), ref low, ref high) and low == -4700 and high == 3100)
}

// Wide RGB integers become fractions of their largest value.
#test
{
    let image  = expect Image.load(getTestFixturePath("samples-rgb-u32-tiles.tiff"))
    let values = pixelValues!{f32}(image.pixels.toSlice())
    Swag.require(image.pixelFormat == .RGBF32 and image.width == Width and image.height == Height)
    for y in Height
    {
        for x in Width
        {
            let pixel = values[((Height - 1 - y) * Width + x) * 3 until values.count]
            Swag.require(Math.abs(pixel[0] - cast(f32, x) / 36) < 1e-6)
            Swag.require(Math.abs(pixel[1] - cast(f32, y) / 28) < 1e-6)
            Swag.require(pixel[2] == 0.5)
        }
    }
}

// 24-bit floating point covers its smallest subnormal and infinity.
#test
{
    let image = expect Image.load(getTestFixturePath("samples-float24.tiff"))
    let words = pixelValues!{u32}(image.pixels.toSlice())
    Swag.require(image.pixelFormat == .GrayF32 and image.width == 4)
    Swag.require(words[0] == 0x3F80_0000 and
                 words[1] == 0xC020_0000 and
                 words[2] == 49_u32 << 23 and
                 words[3] == 0x7F80_0000)
}

// Old-style JPEG strips with their tables in separate fields rebuild one 4:2:0 image.
#test
{
    let image = expect Image.load(getTestFixturePath("old-jpeg-tables.tiff"))
    Swag.require(image.width == 61 and image.height == 45)
    for y in image.height
    {
        for x in image.width
        {
            let color = image.pixelColor(x, y)
            Swag.require(Math.abs(cast(s32, color.r) - (x * 2 + 20)) <= 12)
            Swag.require(Math.abs(cast(s32, color.g) - y * 3) <= 12)
            Swag.require(Math.abs(cast(s32, color.b) - (x * y / 40 + 10)) <= 24)
        }
    }
}
