#global #[Swag.StrictSafety]

//! Format: X BitMap, stored as a C array.
//! Supported: X11 byte arrays and X10 word arrays with LSB-first rows.
//! Role: Reads bitmap dimensions and integer initializers into Gray8 storage.
//

#global namespace Xbm
#global private

using Core, Core.Errors, Swag

internal struct Decoder {}

struct Tokens
{
    source: [..] const u8
    offset: u64
}

func space(byte: u8)->bool => byte == ' ' or (byte >= 9 and byte <= 13)

func punctuation(byte: u8)->bool
{
    return byte == '#' or
           byte == '=' or
           byte == '[' or
           byte == ']' or
           byte == '{' or
           byte == '}' or
           byte == ',' or
           byte == ';' or
           byte == '/'
}

impl Tokens
{
    mtd skipSpacing() fail
    {
        while .offset < .source.count
        {
            if space(.source[.offset])
            {
                .offset += 1
                continue
            }

            if .source[.offset] != '/' or .source.count - .offset < 2
            {
                return
            }

            let next = .source[.offset + 1]
            switch next
            {
            case '/':
                .offset += 2
                while .offset < .source.count and .source[.offset] != '\n'
                {
                    .offset += 1
                }

            case '*':
                .offset += 2
                while .source.count - .offset >= 2 and
                      (.source[.offset] != '*' or .source[.offset + 1] != '/')
                {
                    .offset += 1
                }

                if .source.count - .offset < 2
                {
                    fail InvalidFormatError{"XBM comment is unterminated"}
                }

                .offset += 2

            default:
                return
            }
        }
    }

    mtd next()->string fail
    {
        try .skipSpacing()
        if .offset == .source.count
        {
            return ""
        }

        let first = .offset
        .offset += 1
        if not punctuation(.source[first])
        {
            while .offset < .source.count and
                  not space(.source[.offset]) and
                  not punctuation(.source[.offset])
            {
                .offset += 1
            }
        }

        return cast(string, .source[first until .offset])
    }

    mtd requireToken(value: string) fail
    {
        if try .next() != value
        {
            fail InvalidFormatError{"XBM declaration or initializer is malformed"}
        }
    }

    mtd readInitializer()->struct {value: u32, separator: string} fail
    {
        try .skipSpacing()
        if .source.count - .offset >= 5
        {
            let at = .source[.offset until .offset + 5]
            if at[0] == '0' and (at[1] | 32) == 'x' and at[4] == ','
            {
                let high = HexDigits[at[2]]
                let low  = HexDigits[at[3]]
                if (high | low) < 16
                {
                    .offset += 5
                    return {value: (cast(u32, high) << 4) | low, separator: ","}
                }
            }
        }

        return {value: try readNumber(try .next()), separator: try .next()}
    }
}

func makeHexDigits()->[256] u8
{
    var result: #returntype
    for byte in 256
    {
        let c     = cast(u8, byte)
        let lower = c | 32
        var digit = 16_u8
        if Latin1.isDigit(c)
        {
            digit = c - '0'
        }
        else if lower >= 'a' and lower <= 'f'
        {
            digit = lower - 'a' + 10
        }

        result[byte] = digit
    }

    return result
}

func makePixels()->[256] [8] u8
{
    var result: #returntype
    for value in 256
    {
        for bit in 8
        {
            result[value][bit] = (value & (1 << bit)) != 0 ? 0 : 255
        }
    }

    return result
}

const HexDigits  = #run makeHexDigits()
const MonoPixels = #run makePixels()

func readNumber(token: string)->u32 fail
{
    let hex   = token.count >= 2 and token[0] == '0' and (token[1] | 32) == 'x'
    let start = hex ? 2_u64 : 0_u64
    let base  = hex ? 16_u32 : 10_u32
    if start == token.count
    {
        fail InvalidFormatError{"XBM number is missing"}
    }

    var value: u32
    for at in start until token.count
    {
        let byte  = token[at]
        let lower = byte | 32
        var digit = 16_u32
        if Latin1.isDigit(byte)
        {
            digit = byte - '0'
        }
        else if lower >= 'a' and lower <= 'f'
        {
            digit = lower - 'a' + 10
        }

        if digit >= base or value > (U32.Max - digit) / base
        {
            fail InvalidFormatError{"XBM number is invalid or too large"}
        }

        value = value * base + digit
    }

    return value
}

struct Header
{
    width, height: u32
    valueBits:     u32
}

func readHeader(tokens: *Tokens)->Header fail
{
    var result: #returntype
    var widthName  = ""
    var heightName = ""
    var token      = try tokens.next()
    while token == "#"
    {
        try tokens.requireToken("define")
        let name  = try tokens.next()
        let value = try tokens.next()
        if Utf8.endsWith(name, "_width")
        {
            widthName    = name[0 until name.count - 6]
            result.width = try readNumber(value)
        }
        else if Utf8.endsWith(name, "_height")
        {
            heightName    = name[0 until name.count - 7]
            result.height = try readNumber(value)
        }

        token = try tokens.next()
    }

    if token != "static" or not result.width or not result.height or widthName != heightName
    {
        fail InvalidFormatError{"XBM needs matching dimensions and a static array"}
    }

    var elementType = try tokens.next()
    while elementType == "const" or elementType == "unsigned" or elementType == "signed"
    {
        elementType = try tokens.next()
    }

    switch elementType
    {
    case "char":  result.valueBits = 8
    case "short": result.valueBits = 16
    default:      fail UnsupportedFormatError{"XBM elements must be bytes or 16-bit words"}
    }

    let name = try tokens.next()
    if not Utf8.endsWith(name, "_bits") or name[0 until name.count - 5] != widthName
    {
        fail InvalidFormatError{"XBM array and dimensions name different bitmaps"}
    }

    try tokens.requireToken("[")
    let bound = try tokens.next()
    if bound != "]"
    {
        discard try readNumber(bound)
        try tokens.requireToken("]")
    }

    try tokens.requireToken("=")
    try tokens.requireToken("{")
    return result
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"XBM - X BitMap", ".xbm"}

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        var tokens = Tokens{source: bytes}
        let header = try readHeader(ref tokens)
        if header.width > S32.Max or header.height > S32.Max
        {
            fail UnsupportedFormatError{"XBM dimensions exceed the image limits"}
        }

        try options.checkImage(cast(s32, header.width), cast(s32, header.height), .Gray8)
        let valuesPerRow = (header.width + header.valueBits - 1) / header.valueBits
        let valueCount   = cast(u64, valuesPerRow) * header.height
        if valueCount * 2 > bytes.count - tokens.offset
        {
            fail InvalidFormatError{"XBM initializer is shorter than its pixel data"}
        }

        var image: Image
        image.init(cast(s32, header.width), cast(s32, header.height), .Gray8)
        if not options.decodePixels
        {
            return image
        }

        image.allocPixels()
        let maxValue  = (1_u32 << header.valueBits) - 1
        var separator = ""
        for row in header.height
        {
            var target = image.pixels.toSlice()[cast(u64, (header.height - row - 1)) * header.width to]
            for index in valuesPerRow
            {
                let item = try tokens.readInitializer()
                if item.value > maxValue
                {
                    fail InvalidFormatError{"XBM initializer exceeds its element width"}
                }

                let count = Math.min(header.valueBits, header.width - index * header.valueBits)
                Slice.copy(target[until Math.min(count, 8)], MonoPixels[item.value & 255][until Math.min(count, 8)])
                if count > 8
                {
                    Slice.copy(target[8 until count], MonoPixels[item.value >> 8][until count - 8])
                }

                target    = target[count to]
                separator = item.separator
                if separator != "," and (row + 1 != header.height or index + 1 != valuesPerRow)
                {
                    fail InvalidFormatError{"XBM initializer needs a comma between elements"}
                }
            }
        }

        if separator == ","
        {
            separator = try tokens.next()
        }

        if separator != "}"
        {
            fail InvalidFormatError{"XBM initializer has extra data or no closing brace"}
        }

        return #move image
    }
}
