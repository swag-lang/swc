#global private

using Swag, Core, Core.Errors

// Returns the length and the position of the first chunk of a type.
func findChunk(encoded: [..] const u8, kind: string)->{ offset, length: u64 }
{
    var offset = 8_u64
    while offset + 12 <= encoded.count
    {
        let length = cast(u64, Math.bigEndianToNative(deref cast(*const u32, encoded.buffer + offset)))
        if Slice.equals(encoded[offset + 4 until offset + 8], cast([..] const u8, kind))
        {
            return {offset + 8, length}
        }

        offset += length + 12
    }

    return {0, 0}
}

// Checks the depth and color type of the header, then the entries of both tables.
func checkPalette(encoded: [..] const u8, bitDepth: u8, colors, translucents: u64)
{
    Swag.require(encoded[24] == bitDepth and encoded[25] == 3)
    Swag.require(findChunk(encoded, "PLTE").length == colors * 3)
    Swag.require(findChunk(encoded, "tRNS").length == translucents)
}

func setPixel(image: *Image, x, y: u32, color: [4] u8)
{
    Memory.copy(image.pixels.storage() + (y * image.width + x) * 4, color, 4)
}

func paintColors(width, height, colors: u32, format: PixelFormat)->Image
{
    var image = Image.create(cast(s32, width), cast(s32, height), .RGBA8)
    for y in height
    {
        for x in width
        {
            let shade = (x * 7 + y * 3) % colors
            let alpha = format.hasAlpha() and shade % 3 == 1 ? cast(u8, 40 + shade / 2) : 255_u8
            setPixel(ref image, x, y, [cast(u8, shade), cast(u8, 255 - shade), cast(u8, (shade * 31) & 255), alpha])
        }
    }

    return image.convertedTo(format)
}

// Every packed depth keeps the exact colors, including its partial last bytes.
#test
{
    for colors in [1_u32, 2, 3, 4, 5, 16, 17, 256]
    {
        for interlace in [false, true]
        {
            for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
            {
                let image        = paintColors(61, 37, colors, format)
                let depth        = colors <= 2 ? 1_u8 : colors <= 4 ? 2_u8 : colors <= 16 ? 4_u8 : 8_u8
                let translucents = format.hasAlpha() ? (colors + 1) / 3 : 0
                let encoded      = expect image.encodeToBytes("image.png", Png.EncodeOptions{palette: .Exact, interlace: interlace})
                checkPalette(encoded.toSlice(), depth, colors, translucents)
                let decoded = expect Image.decode("image.png", encoded.toSlice())
                Swag.require(decoded.pixelFormat == (translucents ? .RGBA8 : .RGB8))
                Swag.require(Slice.equals(decoded.convertedTo(.RGBA8).pixels.toSlice(), image.convertedTo(.RGBA8).pixels.toSlice()))
            }
        }
    }
}

// An exact palette never replaces samples that it cannot keep.
#test
{
    let image   = paintColors(61, 37, 17, .RGB8)
    let encoded = expect image.encodeToBytes("image.png", Png.EncodeOptions{palette: .Exact, paletteColors: 16})
    Swag.require(encoded[24] == 8 and encoded[25] == 2)
    let decoded = expect Image.decode("image.png", encoded.toSlice())
    Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))

    let deep = expect Image.create(4, 4, .RGB16).encodeToBytes("image.png", Png.EncodeOptions{palette: .Exact})
    Swag.require(deep[24] == 16 and deep[25] == 2)
}

func meanSquaredError(a, b: Image)->f64
{
    var total: f64
    for i in a.pixels.count
    {
        let gap = cast(f64, a.pixels[i]) - b.pixels[i]
        total += gap * gap
    }

    return total / cast(f64, a.pixels.count)
}

// A quantized palette bounds the error of a smooth image and keeps opaque pixels opaque.
#test
{
    var image = Image.create(160, 120, .RGBA8)
    for y in 120_u32
    {
        for x in 160_u32
        {
            setPixel(ref image, x, y, [cast(u8, x * 3 / 2), cast(u8, y * 2), cast(u8, 200 - x), 255])
        }
    }

    for dithering in [false, true]
    {
        var previous = 0_f64
        for colors in [256_u32, 64, 8]
        {
            let encoded = expect image.encodeToBytes("image.png", Png.EncodeOptions{palette: .Quantized, paletteColors: colors, dithering: dithering})
            checkPalette(encoded.toSlice(), colors > 16 ? 8_u8 : 4_u8, colors, 0)
            let decoded = expect Image.decode("image.png", encoded.toSlice())
            let gap     = meanSquaredError(image, decoded.convertedTo(.RGBA8))
            Swag.require(gap > previous)
            previous = gap
            if colors == 256
            {
                Swag.require(gap < (dithering ? 60_f64 : 30_f64))
            }
        }
    }
}

// Colors under full transparency share one entry.
#test
{
    var image = Image.create(64, 64, .RGBA8)
    for y in 64_u32
    {
        for x in 64_u32
        {
            setPixel(ref image, x, y, x < 32 ? [cast(u8, x * 7), cast(u8, y * 3), 9_u8, 0_u8] : [200_u8, 100_u8, 50_u8, 255_u8])
        }
    }

    let encoded = expect image.encodeToBytes("image.png", Png.EncodeOptions{palette: .Quantized})
    checkPalette(encoded.toSlice(), 1, 2, 1)
    let decoded = expect Image.decode("image.png", encoded.toSlice())
    Swag.require(decoded.pixelColor(3, 3).a == 0 and decoded.pixelColor(40, 3) == Color.fromRgb(200, 100, 50))
}

#test
{
    let image = Image.create(2, 2, .RGB8)
    for colors in [0_u32, 1, 257]
    {
        var error: Swag.Error
        discard catch image.encodeToBytes("image.png", Png.EncodeOptions{palette: .Exact, paletteColors: colors}) into error
        Swag.require(error.value() is BadParameterError)
    }
}
