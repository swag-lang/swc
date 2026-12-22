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
