//! Format: X PixMap version 3 encoder.
//! Supported: Gray8, GrayAlpha8, RGB8, BGR8, RGBA8, and BGRA8 with binary alpha.
//! Role: Writes indexed C-array XPM data with a printable, quote-safe color alphabet.
//
#global #[Swag.StrictSafety]
#global namespace Xpm

using Core, Core.Errors

private const SymbolAlphabet = "!#$%&'()*+,-./0123456789:;<=>@ABCDEFGHIJKLMNOPQRSTUVWXYZ[]^_`{|}~"

private struct Color
{
    red, green, blue: u8
    transparent:      bool
}

internal struct Encoder {}

private func colorKey(format: PixelFormat, pixel: [..] const u8)->u32 fail
{
    var red, green, blue: u8
    var transparent = false
    switch format
    {
    case .Gray8:
        red   = pixel[0]
        green = pixel[0]
        blue  = pixel[0]

    case .GrayAlpha8:
        if pixel[1] != 0 and pixel[1] != 255
        {
            fail UnsupportedFormatError{"XPM supports only fully opaque or fully transparent pixels"}
        }

        red         = pixel[0]
        green       = pixel[0]
        blue        = pixel[0]
        transparent = pixel[1] == 0

    case .RGB8:
        red   = pixel[0]
        green = pixel[1]
        blue  = pixel[2]

    case .BGR8:
        red   = pixel[2]
        green = pixel[1]
        blue  = pixel[0]

    case .RGBA8:
        if pixel[3] != 0 and pixel[3] != 255
        {
            fail UnsupportedFormatError{"XPM supports only fully opaque or fully transparent pixels"}
        }

        red         = pixel[0]
        green       = pixel[1]
        blue        = pixel[2]
        transparent = pixel[3] == 0

    case .BGRA8:
        if pixel[3] != 0 and pixel[3] != 255
        {
            fail UnsupportedFormatError{"XPM supports only fully opaque or fully transparent pixels"}
        }

        red         = pixel[2]
        green       = pixel[1]
        blue        = pixel[0]
        transparent = pixel[3] == 0

    default:
        fail UnsupportedFormatError{"XPM supports Gray8, GrayAlpha8, RGB8, BGR8, RGBA8, and BGRA8 pixels"}
    }

    if transparent
    {
        red   = 0
        green = 0
        blue  = 0
    }

    return (transparent ? 0x01000000_u32 : 0_u32) | (cast(u32, red) << 16) | (cast(u32, green) << 8) | blue
}

#[Inline]
private func colorHash(key: u32)->u32 => (key * #wrap 0x9E3779B9_u32) >> 1

#[Inline]
private func findColorSlot(table: [..] const u64, mask: u64, key: u32)->u64
{
    var slot  = cast(u64, colorHash(key)) & mask
    var entry = table[slot]
    while entry and cast(u32, entry >> 32) != key
    {
        slot  = (slot + 1) & mask
        entry = table[slot]
    }

    return slot
}

private func growColorTable(table: *Array!{u64})
    where ends table
{
    let oldCount = table.count
    var larger: Array!{u64}
    larger.resize(oldCount * 2)
    let mask = larger.count - 1
    for index in table.count
    {
        let entry = table[index]
        if not entry
        {
            continue
        }

        let key  = cast(u32, entry >> 32)
        let slot = findColorSlot(larger.toSlice(), mask, key)
        larger[slot] = entry
    }

    deref table = #move larger
}

private func writeCode(result: *ConcatBuffer, index: u32, symbols: u32)
    where ends result.firstBucket
{
    var digits: [4] u8
    var value = index
    for digit in symbols
    {
        let at = symbols - digit - 1
        digits[at] = SymbolAlphabet[value % cast(u32, SymbolAlphabet.count)]
        value      /= cast(u32, SymbolAlphabet.count)
    }

    result.addBytes(digits[until symbols])
}

private func writeHexByte(result: *ConcatBuffer, value: u8)
    where ends result.firstBucket
{
    const Hex = "0123456789ABCDEF"
    result.addNative(Hex[value >> 4])
    result.addNative(Hex[value & 15])
}

private func writeQuoteStart(result: *ConcatBuffer)
    where ends result.firstBucket
{
    result.addBytes("\"")
}

private func writeQuoteEnd(result: *ConcatBuffer, comma: bool)
    where ends result.firstBucket
{
    result.addBytes(comma ? "\",\n" : "\"\n")
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"X PixMap", ".xpm;.picon"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result
    {
        if options
        {
            fail BadParameterError{"XPM encoder does not take options"}
        }

        if image.width <= 0 or image.height <= 0 or not image.isValid() or not image.pixels.buffer
        {
            fail InvalidFormatError{"invalid image"}
        }

        let format = image.pixelFormat
        if format != .Gray8 and
           format != .GrayAlpha8 and
           format != .RGB8 and
           format != .BGR8 and
           format != .RGBA8 and
           format != .BGRA8
        {
            fail UnsupportedFormatError{"XPM supports Gray8, GrayAlpha8, RGB8, BGR8, RGBA8, and BGRA8 pixels"}
        }

        let width        = cast(u64, image.width)
        let height       = cast(u64, image.height)
        let channels     = cast(u64, image.bytesPerPixel)
        let rowBytes     = width * channels
        let stride       = cast(u64, image.rowStride)
        let storageBytes = stride * height
        if stride < rowBytes or image.pixels.count < storageBytes
        {
            fail InvalidFormatError{"image pixel storage is shorter than its XPM raster"}
        }

        var indexTable: Array!{u64}
        indexTable.resize(256)
        var colors: Array!{Color}
        let pixels = image.pixels.toSlice()
        for outputY in height
        {
            let sourceY = height - outputY - 1
            let row     = pixels[sourceY * stride to][until rowBytes]
            for x in width
            {
                let key  = try colorKey(format, row[x * channels to][until channels])
                var slot = findColorSlot(indexTable.toSlice(), indexTable.count - 1, key)
                if not indexTable[slot]
                {
                    if colors.count * 2 >= indexTable.count
                    {
                        growColorTable(ref indexTable)
                        slot = findColorSlot(indexTable.toSlice(), indexTable.count - 1, key)
                    }

                    let colorIndex = cast(u32, colors.count)
                    colors.add(Color{cast(u8, (key >> 16) & 0xFF), cast(u8, (key >> 8) & 0xFF), cast(u8, key & 0xFF), (key & 0x01000000) != 0})
                    indexTable[slot] = (cast(u64, key) << 32) | (cast(u64, colorIndex) + 1)
                }
            }
        }

        if not colors.count
        {
            fail InvalidFormatError{"XPM image has no pixels"}
        }

        var symbols  = 1_u32
        var capacity = cast(u64, SymbolAlphabet.count)
        while capacity < colors.count
        {
            if symbols == 4
            {
                fail UnsupportedFormatError{"XPM palette exceeds the safe symbol alphabet capacity"}
            }

            capacity *= SymbolAlphabet.count
            symbols  += 1
        }

        result.addBytes("/* XPM */\nstatic const char *image[] = {\n")
        writeQuoteStart(result)
        Format.append(result, "% % % %", cast(u32, width), cast(u32, height), cast(u32, colors.count), symbols)
        writeQuoteEnd(result, true)
        for colorIndex in colors.count
        {
            let color = colors[colorIndex]
            writeQuoteStart(result)
            writeCode(result, cast(u32, colorIndex), symbols)
            result.addBytes(" c ")
            if color.transparent
            {
                result.addBytes("None")
            }
            else
            {
                result.addBytes("#")
                writeHexByte(result, color.red)
                writeHexByte(result, color.green)
                writeHexByte(result, color.blue)
            }

            writeQuoteEnd(result, true)
        }

        for outputY in height
        {
            let sourceY = height - outputY - 1
            let row     = pixels[sourceY * stride to][until rowBytes]
            writeQuoteStart(result)
            for x in width
            {
                let key   = try colorKey(format, row[x * channels to][until channels])
                let slot  = findColorSlot(indexTable.toSlice(), indexTable.count - 1, key)
                let color = cast(u32, indexTable[slot] & 0xFFFF_FFFF) - 1
                writeCode(result, color, symbols)
            }

            writeQuoteEnd(result, outputY + 1 < height)
        }

        result.addBytes("};\n")
    }
}
