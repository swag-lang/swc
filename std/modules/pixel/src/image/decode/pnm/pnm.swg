//! Format: Netpbm portable anymap decoder.
//! Supported: Plain and raw PBM, PGM, and PPM (P1–P6), visual PAM, and bottom-up PFM.
//! Not supported: Nonvisual PAM tuple types or multiple images per decode.
//! Role: Validates the header and converts the first raster into packed image storage.
//
#global #[Swag.StrictSafety]
#global namespace Pnm

using Swag, Core, Core.Errors

internal struct Decoder {}

private struct Input
{
    source: [..] const u8
    offset: u64
}

#[Swag.Inline]
private func isSpace(value: u8)->bool => value == ' ' or (value >= 9 and value <= 13)

impl Input
{
    mtd skipComment()
    {
        while .offset < .source.count and .source[.offset] != 10 and .source[.offset] != 13
        {
            .offset += 1
        }
    }

    mtd skipSpaceAndComments()
    {
        while .offset < .source.count
        {
            let value = .source[.offset]
            if value == '#'
            {
                .skipComment()
            }
            else if isSpace(value)
            {
                .offset += 1
            }
            else
            {
                break
            }
        }
    }

    mtd readDecimal()->u32 fail
    {
        .skipSpaceAndComments()
        if .offset == .source.count or not Latin1.isDigit(.source[.offset])
        {
            fail InvalidFormatError{"Netpbm data is missing a decimal value"}
        }

        var result: u32
        while .offset < .source.count
        {
            let value = .source[.offset]
            if not Latin1.isDigit(value)
            {
                if not isSpace(value) and value != '#'
                {
                    fail InvalidFormatError{"Netpbm decimal value has an invalid separator"}
                }

                break
            }

            let digit = cast(u32, value - '0')
            if result > (Swag.U32.Max - digit) / 10
            {
                fail InvalidFormatError{"Netpbm decimal value is out of range"}
            }

            result  = 10 * result + digit
            .offset += 1
        }

        return result
    }

    mtd readWord()->string
    {
        .skipSpaceAndComments()
        let start = .offset
        while .offset < .source.count and not isSpace(.source[.offset]) and .source[.offset] != '#'
        {
            .offset += 1
        }

        return cast(string, .source[start until .offset])
    }

    mtd readLine()->[..] const u8 fail
    {
        let start = .offset
        while .offset < .source.count and .source[.offset] != 10
        {
            .offset += 1
        }

        if .offset == .source.count
        {
            fail InvalidFormatError{"Netpbm PAM header line is truncated"}
        }

        let line = .source[start until .offset]
        .offset += 1
        return line
    }

    mtd readPlainBitmapSample()->u8 fail
    {
        .skipSpaceAndComments()
        if .offset == .source.count or not Latin1.isBinDigit(.source[.offset])
        {
            fail InvalidFormatError{"Netpbm plain bitmap sample must be zero or one"}
        }

        let value = .source[.offset]
        .offset += 1
        return value == '1' ? 0_u8 : 255_u8
    }

    mtd beginBinary(byteCount: u64) fail
    {
        if .offset < .source.count and .source[.offset] == '#'
        {
            .skipComment()
        }

        if .offset == .source.count or not isSpace(.source[.offset])
        {
            fail InvalidFormatError{"Netpbm binary raster is missing its separator"}
        }

        let separator = .source[.offset]
        .offset += 1

        // Binary pixels can themselves start with whitespace. Accept a paired CRLF
        // only when the second byte accounts for the excess in a standalone raster.
        let remaining = .source.count - .offset
        if separator == 13 and
           remaining > byteCount and
           remaining - byteCount == 1 and
           .source[.offset] == 10
        {
            .offset += 1
        }

        if byteCount > .source.count - .offset
        {
            fail InvalidFormatError{"Netpbm binary raster is truncated"}
        }
    }
}

// Recognizes the header fields following the two-character portable anymap signature.
internal func hasAnymapHeader(bytes: [..] const u8)->bool
{
    if bytes.count < 3 or bytes[0] != 'P' or (not isSpace(bytes[2]) and bytes[2] != '#')
    {
        return false
    }

    var input = Input{bytes, 2}
    let kind  = bytes[1]
    if kind == '7'
    {
        let newline = Utf8.indexOf(bytes, '\n'_rune)
        if newline == Swag.U64.Max
        {
            return false
        }

        var magicLine = Input{bytes[2 until newline], 0}
        if magicLine.readWord().count
        {
            return false
        }

        input.offset = newline + 1
        let field = input.readWord()
        return field == "WIDTH" or
               field == "HEIGHT" or
               field == "DEPTH" or
               field == "MAXVAL" or
               field == "TUPLTYPE"
    }

    if kind < '1' or kind > '6'
    {
        return false
    }

    let fieldCount = kind == '1' or kind == '4' ? 2 : 3
    for fieldCount
    {
        let value = input.readWord()
        if not value.count or input.offset == bytes.count
        {
            return false
        }

        var nonzero = false
        for digit in value
        {
            if not Latin1.isDigit(digit)
            {
                return false
            }

            nonzero = nonzero or digit != '0'
        }

        if not nonzero
        {
            return false
        }
    }

    return true
}

#[Swag.Inline]
private func normalize(value, sourceMax, targetMax: u32)->u32 fail
{
    if value > sourceMax
    {
        fail InvalidFormatError{"Netpbm sample exceeds the declared maximum"}
    }

    return (value * targetMax + sourceMax / 2) / sourceMax
}

private func decodeBitmap(input: *Input, image: *Image, binary: bool) fail
{
    let output = image.pixels.toSlice()
    let width  = cast(u64, image.width)
    let height = cast(u64, image.height)
    let stride = cast(u64, image.rowStride)
    for y in height
    {
        let target = output[(height - y - 1) * stride until (height - y) * stride]
        if binary
        {
            let row    = input.source[input.offset to]
            let groups = width / 8
            for i in groups
            {
                // Place each source bit in its own byte, in most-significant-bit order.
                let bits  = cast(u64, row[i]) * #wrap 0x8040_2010_0804_0201_u64
                let lanes = (bits & 0x8080_8080_8080_8080_u64) >> 7
                Math.writeLittleEndian(target, i * 8, ~(lanes * 255))
            }

            for x in groups * 8 until width
            {
                let bit = (row[groups] >> (7 - (x & 7))) & 1
                target[x] = bit ? 0_u8 : 255_u8
            }

            input.offset += (width + 7) / 8
        }
        else
        {
            for x in width
            {
                target[x] = try input.readPlainBitmapSample()
            }
        }
    }
}

private func decodeSamples!{WIDE: bool}(input: *Input, image: *Image, maxValue: u32, binary: bool) fail
{
    let output        = image.pixels.toSlice()
    let height        = cast(u64, image.height)
    let stride        = cast(u64, image.rowStride)
    let samplesPerRow = stride / (WIDE ? 2 : 1)
    for y in height
    {
        let target = output[(height - y - 1) * stride until (height - y) * stride]
        #static if WIDE
        {
            if binary
            {
                let row = input.source[input.offset to]
                if maxValue == Swag.U16.Max
                {
                    let bytes = samplesPerRow * 2
                    #static if Core.BIG_ENDIAN
                    {
                        Slice.copy(target[0 until bytes], row[0 until bytes])
                    }
                    else
                    {
                        Dpx.swapSampleBytes!{16}(row[0 until bytes], target[0 until bytes], samplesPerRow)
                    }
                }
                else
                {
                    for sample in samplesPerRow
                    {
                        let value = cast(u32, Math.readBigEndian!{u16}(row, sample * 2))
                        Slice.storeAt(target, sample * 2, cast(u16, (try normalize(value, maxValue, Swag.U16.Max))))
                    }
                }

                input.offset += samplesPerRow * 2
            }
            else
            {
                for sample in samplesPerRow
                {
                    let value = try input.readDecimal()
                    Slice.storeAt(target, sample * 2, cast(u16, (try normalize(value, maxValue, Swag.U16.Max))))
                }
            }
        }
        else
        {
            if binary
            {
                let row = input.source[input.offset to]
                if maxValue == Swag.U8.Max
                {
                    Slice.copy(target[0 until samplesPerRow], row[0 until samplesPerRow])
                }
                else
                {
                    for sample in samplesPerRow
                    {
                        target[sample] = cast(u8, (try normalize(row[sample], maxValue, Swag.U8.Max)))
                    }
                }

                input.offset += samplesPerRow
            }
            else
            {
                for sample in samplesPerRow
                {
                    let value = try input.readDecimal()
                    target[sample] = cast(u8, (try normalize(value, maxValue, Swag.U8.Max)))
                }
            }
        }
    }
}

private func checkGeometry(width, height: u32, format: PixelFormat, options: DecodeOptions) fail
{
    if width == 0 or height == 0
    {
        fail InvalidFormatError{"Netpbm dimensions must be positive"}
    }

    let bytesPerPixel = cast(u32, format.bitsPerPixel() / 8)
    if width > cast(u32, Swag.S32.Max) / bytesPerPixel or height > cast(u32, Swag.S32.Max)
    {
        fail UnsupportedFormatError{"Netpbm dimensions exceed the image limits"}
    }

    try options.checkImage(cast(s32, width), cast(s32, height), format)
}

private func readPamField(line: *Input, field: *u32) fail
{
    if deref field
    {
        fail InvalidFormatError{"Netpbm PAM header repeats a required field"}
    }

    let value = try line.readDecimal()
    if not value or line.readWord().count
    {
        fail InvalidFormatError{"Netpbm PAM header field requires one positive decimal value"}
    }

    deref field = value
}

private func decodePam(buffer: [..] const u8, options: DecodeOptions)->Image fail
{
    var input = Input{buffer, 0}
    var magic = Input{try input.readLine(), 0}
    if magic.readWord() != "P7" or magic.readWord().count
    {
        fail InvalidFormatError{"Netpbm PAM magic line is invalid"}
    }

    var width, height, depth, maxValue: u32
    var tuple: string = ""
    while true
    {
        var line  = Input{try input.readLine(), 0}
        let field = line.readWord()
        if field == "ENDHDR"
        {
            if line.readWord().count
            {
                fail InvalidFormatError{"Netpbm PAM ENDHDR has an unexpected value"}
            }

            break
        }

        switch field
        {
        case "":
            continue

        case "WIDTH":
            try readPamField(ref line, ref width)

        case "HEIGHT":
            try readPamField(ref line, ref height)

        case "DEPTH":
            try readPamField(ref line, ref depth)

        case "MAXVAL":
            try readPamField(ref line, ref maxValue)

        case "TUPLTYPE":
            if tuple.count
            {
                fail UnsupportedFormatError{"Netpbm PAM compound tuple types are not supported"}
            }

            tuple = line.readWord()
            if not tuple.count
            {
                fail InvalidFormatError{"Netpbm PAM tuple type is missing its value"}
            }

            if line.readWord().count
            {
                fail UnsupportedFormatError{"Netpbm PAM compound tuple types are not supported"}
            }

        default:
            fail InvalidFormatError{"Netpbm PAM header has an unknown field"}
        }
    }

    if not depth or not maxValue or maxValue > Swag.U16.Max
    {
        fail InvalidFormatError{"Netpbm PAM depth or sample maximum is invalid"}
    }

    var tupleDepth = depth
    switch tuple
    {
    case "":
        break

    case "BLACKANDWHITE":
        tupleDepth = 1
        if maxValue != 1
        {
            fail InvalidFormatError{"Netpbm PAM black and white maximum must be one"}
        }

    case "BLACKANDWHITE_ALPHA":
        tupleDepth = 2
        if maxValue != 1
        {
            fail InvalidFormatError{"Netpbm PAM black and white maximum must be one"}
        }

    case "GRAYSCALE":
        tupleDepth = 1

    case "GRAYSCALE_ALPHA":
        tupleDepth = 2

    case "RGB":
        tupleDepth = 3

    case "RGB_ALPHA":
        tupleDepth = 4

    default:
        fail UnsupportedFormatError{"Netpbm PAM tuple type is not a supported visual image"}
    }

    if tupleDepth != depth
    {
        fail InvalidFormatError{"Netpbm PAM depth disagrees with its tuple type"}
    }

    if depth > 4
    {
        fail UnsupportedFormatError{"Netpbm PAM visual images require at most four channels"}
    }

    const Narrow: [4] PixelFormat = [.Gray8, .GrayAlpha8, .RGB8, .RGBA8]
    const Wide:   [4] PixelFormat = [.Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    let wide   = maxValue > Swag.U8.Max
    let format = wide ? Wide[depth - 1] : Narrow[depth - 1]
    try checkGeometry(width, height, format, options)

    let imageWidth  = cast(s32, width)
    let imageHeight = cast(s32, height)
    if not options.decodePixels
    {
        return Image.describe(imageWidth, imageHeight, format)
    }

    let bytesPerPixel = cast(u64, format.bitsPerPixel() / 8)
    if cast(u64, width) * height * bytesPerPixel > buffer.count - input.offset
    {
        fail InvalidFormatError{"Netpbm PAM raster is truncated"}
    }

    var image = Image.create(imageWidth, imageHeight, format)
    if wide
    {
        try decodeSamples!{true}(ref input, ref image, maxValue, true)
    }
    else
    {
        try decodeSamples!{false}(ref input, ref image, maxValue, true)
    }

    return #move image
}

private func scalePfm!{SWAP: bool}(source: [..] const u8, target: [..] u8, count: u64, factor: f32)
{
    using Math.Simd
    var i: u64
    while count - i >= 4
    {
        let input = Slice.loadAt!{U32x4}(source, i * 4)
        #static if SWAP
        {
            let bits = Math.byteSwap(input)
        }
        else
        {
            let bits = input
        }

        Slice.storeAt(target, i * 4, cast #bit(F32x4, bits) / factor)
        i += 4
    }

    for sample in i until count
    {
        let word = Slice.loadAt!{u32}(source, sample * 4)
        #static if SWAP
        {
            let bits = Math.byteSwap(word)
        }
        else
        {
            let bits = word
        }

        Slice.storeAt(target, sample * 4, cast #bit(f32, bits) / factor)
    }
}

private func decodePfm(buffer: [..] const u8, options: DecodeOptions)->Image fail
{
    var input  = Input{buffer, 2}
    let width  = try input.readDecimal()
    let height = try input.readDecimal()
    let token  = input.readWord()
    let scale  = catch StrConv.parseF32Invariant(token)
    {
        fail InvalidFormatError{"Netpbm PFM scale factor is invalid"}
    }

    if scale.ovf or scale.eat != token.count or not Math.isFinite(scale.value) or scale.value == 0
    {
        fail InvalidFormatError{"Netpbm PFM scale factor must be finite and nonzero"}
    }

    let format: PixelFormat = buffer[1] == 'F' ? .RGBF32 : .GrayF32
    try checkGeometry(width, height, format, options)
    let imageWidth  = cast(s32, width)
    let imageHeight = cast(s32, height)
    if not options.decodePixels
    {
        return Image.describe(imageWidth, imageHeight, format)
    }

    let byteCount = cast(u64, width) * height * (format.bitsPerPixel() / 8)
    try input.beginBinary(byteCount)

    // PFM and Image both place the bottom row first.
    var image     = Image.create(imageWidth, imageHeight, format)
    let source    = buffer[input.offset until input.offset + byteCount]
    let target    = image.pixels.toSlice()
    let factor    = Math.abs(scale.value)
    let swapBytes = (scale.value > 0) != Core.BIG_ENDIAN
    if factor == 1
    {
        if swapBytes
        {
            using Math.Simd
            let count = byteCount / 4
            var i: u64
            while count - i >= 4
            {
                Slice.storeAt(target, i * 4, Math.byteSwap(Slice.loadAt!{U32x4}(source, i * 4)))
                i += 4
            }

            for sample in i until count
            {
                Slice.storeAt(target, sample * 4, Math.byteSwap(Slice.loadAt!{u32}(source, sample * 4)))
            }
        }
        else
        {
            Slice.copy(target[0 until byteCount], source)
        }
    }
    else if swapBytes
    {
        scalePfm!{true}(source, target, byteCount / 4, factor)
    }
    else
    {
        scalePfm!{false}(source, target, byteCount / 4, factor)
    }

    return #move image
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"Netpbm portable anymap", ".pnm;.pbm;.pgm;.ppm;.pam;.pfm"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        if buffer.count < 3 or
           buffer[0] != 'P' or
           (not isSpace(buffer[2]) and buffer[2] != '#')
        {
            fail InvalidFormatError{"Netpbm magic number or header separator is invalid"}
        }

        let kind = buffer[1]
        if kind == '7'
        {
            return try decodePam(buffer, options)
        }

        if kind == 'F' or kind == 'f'
        {
            return try decodePfm(buffer, options)
        }

        if kind < '1' or kind > '6'
        {
            fail InvalidFormatError{"Netpbm magic number is invalid"}
        }

        let bitmap   = kind == '1' or kind == '4'
        let color    = kind == '3' or kind == '6'
        let binary   = kind >= '4'
        var input    = Input{buffer, 2}
        let width    = try input.readDecimal()
        let height   = try input.readDecimal()
        let maxValue = bitmap ? 1_u32 : (try input.readDecimal())
        if maxValue == 0 or maxValue > Swag.U16.Max
        {
            fail InvalidFormatError{"Netpbm sample maximum is invalid"}
        }

        let wide = maxValue > Swag.U8.Max
        let format: PixelFormat = color ? (wide ? .RGB16 : .RGB8) : (wide ? .Gray16 : .Gray8)
        try checkGeometry(width, height, format, options)
        let imageWidth  = cast(s32, width)
        let imageHeight = cast(s32, height)
        if not options.decodePixels
        {
            return Image.describe(imageWidth, imageHeight, format)
        }

        let samplesPerRow = cast(u64, width) * (color ? 3_u64 : 1_u64)
        if binary
        {
            let rowBytes = bitmap ? (cast(u64, width) + 7) / 8 : samplesPerRow * (wide ? 2_u64 : 1_u64)
            try input.beginBinary(rowBytes * height)
        }
        else if samplesPerRow * height > buffer.count - input.offset
        {
            fail InvalidFormatError{"Netpbm plain raster is truncated"}
        }

        var image = Image.create(imageWidth, imageHeight, format)
        if bitmap
        {
            try decodeBitmap(ref input, ref image, binary)
        }
        else if wide
        {
            try decodeSamples!{true}(ref input, ref image, maxValue, binary)
        }
        else
        {
            try decodeSamples!{false}(ref input, ref image, maxValue, binary)
        }

        return #move image
    }
}
