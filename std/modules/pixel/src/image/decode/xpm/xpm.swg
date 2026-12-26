//! Format: X PixMap and PICON decoder.
//! Supported: XPM3 C arrays, natural XPM2 text, X11 colors, and transparent pixels.
//! Role: Parses the pixmap as data and reconstructs its indexed raster.
//
#global #[Swag.StrictSafety]
#global namespace Xpm

using Swag, Core, Core.Errors

internal struct Decoder {}

// The text of the pixmap is a parameter of each function, as a row can show it or show `scratch`.
private struct Lines
{
    offset:        u64
    plain:         bool
    readArrayItem: bool
    scratch:       Array!{u8}
}

private struct Tokens
{
    source: [..] const u8
    offset: u64
}

#[Swag.Inline]
internal func isSpace(value: u8)->bool
    where never locks
    where never writes => value == ' ' or (value >= 9 and value <= 13)

impl Tokens
{
    mtd read()->[..] const u8
    {
        while .offset < .source.count and isSpace(.source[.offset])
        {
            .offset += 1
        }

        let start = .offset
        while .offset < .source.count and not isSpace(.source[.offset])
        {
            .offset += 1
        }

        return .source[start until .offset]
    }
}

// A C string only needs scalar handling at a quote, an escape, or an invalid byte.
private func findCStringByte(source: [..] const u8, offset: u64)->u64
{
    const VectorBytes = #sizeof(Math.Simd.U8x16)
    var index = offset
    if source.count - index >= VectorBytes
    {
        let quote          = Math.Simd.splat(cast(u8, '"'))
        let escape         = Math.Simd.splat(cast(u8, '\\'))
        let lineFeed       = Math.Simd.splat(10_u8)
        let carriageReturn = Math.Simd.splat(13_u8)
        let zero           = Math.Simd.splat(0_u8)
        while source.count - index >= VectorBytes
        {
            let bytes = Slice.loadAt!{Math.Simd.U8x16}(source, index)
            let marks = Math.Simd.bitmask(bytes == quote) | Math.Simd.bitmask(bytes == escape) |
                        Math.Simd.bitmask(bytes == lineFeed) | Math.Simd.bitmask(bytes == carriageReturn) |
                        Math.Simd.bitmask(bytes == zero)
            if marks
            {
                return index + Math.trailingZeros(marks)
            }

            index += VectorBytes
        }
    }

    while index < source.count
    {
        let value = source[index]
        if value == '"' or value == '\\' or value == 10 or value == 13 or value == 0
        {
            break
        }

        index += 1
    }

    return index
}

impl Lines
{
    mtd skipCTrivia(source: [..] const u8) fail
    {
        while .offset < source.count
        {
            let value = source[.offset]
            if isSpace(value)
            {
                .offset += 1
                continue
            }

            if value != '/' or source.count - .offset < 2
            {
                return
            }

            let next = source[.offset + 1]
            if next == '/'
            {
                .offset += 2
                while .offset < source.count and source[.offset] != 10
                {
                    .offset += 1
                }
            }
            else if next == '*'
            {
                .offset += 2
                while source.count - .offset >= 2 and
                      (source[.offset] != '*' or source[.offset + 1] != '/')
                {
                    .offset += 1
                }

                if source.count - .offset < 2
                {
                    fail InvalidFormatError{"XPM C comment is unterminated"}
                }

                .offset += 2
            }
            else
            {
                return
            }
        }
    }

    mtd begin(source: [..] const u8) fail
    {
        while .offset < source.count and isSpace(source[.offset])
        {
            .offset += 1
        }

        let start = .offset
        if source.count - start >= 6 and
           cast(string, source[start until start + 6]) == "! XPM2"
        {
            let magic = try .readNaturalLine(source)
            var words = Tokens{magic, 0}
            if cast(string, words.read()) != "!" or
               cast(string, words.read()) != "XPM2" or
               words.read().count
            {
                fail InvalidFormatError{"XPM2 natural-text signature is invalid"}
            }

            .plain = true
            return
        }

        if source.count - start < 9 or cast(string, source[start until start + 9]) != "/* XPM */"
        {
            fail InvalidFormatError{"XPM signature is invalid"}
        }

        .offset += 9
        while .offset < source.count
        {
            try .skipCTrivia(source)
            if .offset == source.count
            {
                break
            }

            let value = source[.offset]
            .offset += 1
            if value == '{'
            {
                return
            }

            if value == '"' or value == '\'' or value == '}'
            {
                break
            }
        }

        fail InvalidFormatError{"XPM C initializer was not found"}
    }

    mtd readNaturalLine(source: [..] const u8)->[..] const u8 fail
        where result from source
    {
        if .offset == source.count
        {
            fail InvalidFormatError{"XPM text raster is truncated"}
        }

        let first = .offset
        while .offset < source.count and source[.offset] != 10 and source[.offset] != 13
        {
            .offset += 1
        }

        let line = source[first until .offset]
        if .offset < source.count
        {
            let delimiter = source[.offset]
            .offset += 1
            if delimiter == 13 and .offset < source.count and source[.offset] == 10
            {
                .offset += 1
            }
        }

        return line
    }

    mtd appendCEscape(source: [..] const u8) fail
        where ends .scratch
    {
        if .offset == source.count
        {
            fail InvalidFormatError{"XPM C escape is truncated"}
        }

        let value = source[.offset]
        .offset += 1
        switch value
        {
        case '"', '\'', '?', '\\':
            .scratch.add(value)

        case 'a':
            .scratch.add(7)

        case 'b':
            .scratch.add(8)

        case 'f':
            .scratch.add(12)

        case 'n':
            .scratch.add(10)

        case 'r':
            .scratch.add(13)

        case 't':
            .scratch.add(9)

        case 'v':
            .scratch.add(11)

        case 10:

            // C removes a backslash followed by a physical newline.
            return

        case 13:
            if .offset < source.count and source[.offset] == 10
            {
                .offset += 1
            }

        default:
            if value >= '0' and value <= '7'
            {
                var code = cast(u32, value - '0')
                for 2 where .offset < source.count
                {
                    let digit = source[.offset]
                    if digit < '0' or digit > '7'
                    {
                        break
                    }

                    code    = (code << 3) | (digit - '0')
                    .offset += 1
                }

                if code > 0 and code <= Swag.U8.Max
                {
                    .scratch.add(cast(u8, code))
                    return
                }
            }
            else if value == 'x'
            {
                let start = .offset
                var code: u32
                while .offset < source.count and Latin1.isHexDigit(source[.offset])
                {
                    let byte  = source[.offset]
                    let digit = Latin1.isDigit(byte) ? byte - '0' : Latin1.toLower(byte) - 'a' + 10
                    code = (code << 4) | digit
                    if code > Swag.U8.Max
                    {
                        break
                    }

                    .offset += 1
                }

                if .offset != start and code > 0 and code <= Swag.U8.Max
                {
                    .scratch.add(cast(u8, code))
                    return
                }
            }

            fail InvalidFormatError{"XPM C escape does not represent a valid byte"}
        }
    }

    mtd readCString(source: [..] const u8)->[..] const u8 fail
        where result from source or .scratch
        where ends .scratch
    {
        if .offset == source.count or source[.offset] != '"'
        {
            fail InvalidFormatError{"XPM C initializer requires a quoted row"}
        }

        .offset += 1
        .scratch.clear()
        var start = .offset
        while true
        {
            .offset = findCStringByte(source, .offset)
            if .offset == source.count
            {
                break
            }

            let value = source[.offset]
            if value == 10 or value == 13 or value == 0
            {
                break
            }

            if value == '"'
            {
                let tail = source[start until .offset]
                .offset += 1
                if .scratch.isEmpty()
                {
                    return tail
                }

                .scratch.add(tail)
                return .scratch.toSlice()
            }

            .scratch.add(source[start until .offset])
            .offset += 1
            try .appendCEscape(source)
            start = .offset
        }

        fail InvalidFormatError{"XPM C string is unterminated"}
    }

    mtd read(source: [..] const u8)->[..] const u8 fail
        where result from source or .scratch
        where ends .scratch
    {
        if .plain
        {
            while true
            {
                let line = try .readNaturalLine(source)
                if line.count and line[0] != '!'
                {
                    return line
                }
            }
        }

        try .skipCTrivia(source)
        if .readArrayItem
        {
            if .offset == source.count or source[.offset] != ','
            {
                fail InvalidFormatError{"XPM C initializer is missing a row separator"}
            }

            .offset += 1
            try .skipCTrivia(source)
        }

        .readArrayItem = true
        return try .readCString(source)
    }

    mtd finish(source: [..] const u8, hasExtensions: bool) fail
        where ends .scratch
    {
        if .plain
        {
            return
        }

        try .skipCTrivia(source)
        if .offset < source.count and source[.offset] == ','
        {
            .offset += 1
            try .skipCTrivia(source)
        }

        if hasExtensions
        {
            while .offset < source.count and source[.offset] == '"'
            {
                discard try .readCString(source)
                try .skipCTrivia(source)
                if .offset == source.count or source[.offset] != ','
                {
                    break
                }

                .offset += 1
                try .skipCTrivia(source)
            }
        }

        if .offset == source.count or source[.offset] != '}'
        {
            fail InvalidFormatError{"XPM C initializer has no closing brace"}
        }
    }
}

private func readDecimal(token: [..] const u8)->u32 fail
{
    if not token.count
    {
        fail InvalidFormatError{"XPM header is missing a decimal value"}
    }

    var value: u32
    for byte in token
    {
        if not Latin1.isDigit(byte)
        {
            fail InvalidFormatError{"XPM header contains an invalid decimal value"}
        }

        let digit = cast(u32, byte - '0')
        if value > (Swag.U32.Max - digit) / 10
        {
            fail InvalidFormatError{"XPM header decimal value is out of range"}
        }

        value = 10 * value + digit
    }

    return value
}

private func colorPriority(token: [..] const u8)->u32
{
    switch cast(string, token)
    {
    case "c":  return 5
    case "g":  return 4
    case "g4": return 3
    case "m":  return 2
    case "s":  return 1
    default:   return 0
    }
}

private func readPaletteColor(line: [..] const u8)->u32 fail
{
    var tokens = Tokens{line, 0}
    var best:   u32
    var chosen: maybe [..] const u8 = null
    while tokens.offset < line.count
    {
        let field = tokens.read()
        if not field.count
        {
            break
        }

        let rank = colorPriority(field)
        if not rank
        {
            fail InvalidFormatError{"XPM palette entry has an unknown color key"}
        }

        while tokens.offset < line.count and isSpace(line[tokens.offset])
        {
            tokens.offset += 1
        }

        let first = tokens.offset
        var end   = first
        while tokens.offset < line.count
        {
            let before = tokens.offset
            let word   = tokens.read()
            if not word.count
            {
                break
            }

            if colorPriority(word)
            {
                tokens.offset = before
                break
            }

            end = tokens.offset
        }

        if first == end
        {
            fail InvalidFormatError{"XPM palette entry is missing a color value"}
        }

        if rank > best
        {
            best   = rank
            chosen = line[first until end]
        }
    }

    if not chosen or best < 2
    {
        fail UnsupportedFormatError{"XPM palette entry requires an unresolved symbolic color"}
    }

    return try decodeColor(chosen)
}

#[Swag.Inline]
private func packKey(bytes: [..] const u8)->u64
{
    var result: u64
    for byte in bytes
    {
        result = (result << 8) | byte
    }

    return result
}

// Zero means undeclared, and one is the palette marker for transparent black.
private const TransparentEntry = 1_u32

private func decodeDirectRow!{Symbols: u64}(target: [..] u8, line: [..] const u8, palette: [..] const u32) fail
{
    for x in target.count / 4
    {
        let key   = packKey(line[x * Symbols to][until Symbols])
        let color = palette[key]
        if not color
        {
            fail InvalidFormatError{"XPM raster contains an undeclared pixel code"}
        }

        Slice.storeAt(target, x * 4, color == TransparentEntry ? 0_u32 : color)
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"X PixMap and PICON", ".xpm;.picon"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        var lines: Lines
        try lines.begin(buffer)
        let header        = try lines.read(buffer)
        var tokens        = Tokens{header, 0}
        let width         = try readDecimal(tokens.read())
        let height        = try readDecimal(tokens.read())
        let colors        = try readDecimal(tokens.read())
        let symbols       = cast(u64, (try readDecimal(tokens.read())))
        let extra         = cast(string, tokens.read())
        var hasExtensions = extra == "XPMEXT"
        if extra.count and not hasExtensions
        {
            discard try readDecimal(cast([..] const u8, extra))
            discard try readDecimal(tokens.read())
            let trailer = cast(string, tokens.read())
            if trailer.count and trailer != "XPMEXT"
            {
                fail InvalidFormatError{"XPM header has an invalid extension marker"}
            }

            hasExtensions = trailer == "XPMEXT"
        }

        if tokens.read().count or not width or not height or not colors or not symbols
        {
            fail InvalidFormatError{"XPM header has invalid dimensions or palette geometry"}
        }

        const MaxPaletteSize = 1_u32 << 20
        if width > cast(u32, Swag.S32.Max) / 4 or
           height > cast(u32, Swag.S32.Max) or
           symbols > 8 or
           colors > MaxPaletteSize
        {
            fail UnsupportedFormatError{"XPM dimensions or palette exceed the supported limits"}
        }

        if symbols < 4 and colors > 1_u32 << (8 * symbols)
        {
            fail InvalidFormatError{"XPM palette has more colors than its pixel codes can represent"}
        }

        let imageWidth  = cast(s32, width)
        let imageHeight = cast(s32, height)
        try options.checkImage(imageWidth, imageHeight, .RGBA8)
        if not options.decodePixels
        {
            return Image.describe(imageWidth, imageHeight, .RGBA8)
        }

        let rasterWidth = cast(u64, width) * symbols
        let minimumSize = cast(u64, height) * rasterWidth + cast(u64, colors) * (symbols + 3)
        if minimumSize > buffer.count - lines.offset
        {
            fail InvalidFormatError{"XPM palette or raster is truncated"}
        }

        // The two-byte table takes 256 KiB. Small icons benefit from the sparse lookup.
        const MinDenseTwoBytePixels = 2048
        let useDirect = symbols == 1 or (symbols == 2 and cast(u64, width) * height >= MinDenseTwoBytePixels)
        var direct:  Array!{u32}
        var palette: HashTable!{u64, u32}
        if useDirect
        {
            direct.resize(1_u64 << (8 * symbols))
        }
        else
        {
            palette.reserve(cast(u64, colors) * 2)
        }

        for colors
        {
            let line = try lines.read(buffer)
            if line.count <= symbols or not isSpace(line[symbols])
            {
                fail InvalidFormatError{"XPM palette entry does not contain a full pixel code and color"}
            }

            let key   = packKey(line[until symbols])
            let color = Math.littleEndianToNative(try readPaletteColor(line[symbols until line.count]))
            if useDirect
            {
                if direct[key]
                {
                    fail InvalidFormatError{"XPM palette contains a duplicate pixel code"}
                }

                direct[key] = color ? color : TransparentEntry
            }
            else
            {
                if palette.tryFind(key)
                {
                    fail InvalidFormatError{"XPM palette contains a duplicate pixel code"}
                }

                discard palette.add(key, color)
            }
        }

        var image  = Image.create(imageWidth, imageHeight, .RGBA8)
        let output = image.pixels.toSlice()
        for y in height
        {
            let line = try lines.read(buffer)
            if line.count != rasterWidth
            {
                fail InvalidFormatError{"XPM raster row does not match the declared pixel count"}
            }

            let target = output[cast(u64, height - y - 1) * cast(u64, image.rowStride) to][until image.rowStride]
            if symbols == 1
            {
                try decodeDirectRow!{1}(target, line, direct.toSlice())
                continue
            }

            if useDirect
            {
                try decodeDirectRow!{2}(target, line, direct.toSlice())
                continue
            }

            for x in cast(u64, width)
            {
                let key   = packKey(line[x * symbols to][until symbols])
                let entry = palette.tryFind(key)
                if not entry
                {
                    fail InvalidFormatError{"XPM raster contains an undeclared pixel code"}
                }

                Slice.storeAt(target, x * 4, entry.value)
            }
        }

        try lines.finish(buffer, hasExtensions)
        return #move image
    }
}
