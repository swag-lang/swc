#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// The LZW example of the PDF specification, which exercises the clear code, the
// output-before-definition case, and the end-of-data code in nine bytes.
#test
{
    let encoded: [9] u8  = [0x80, 0x0B, 0x60, 0x50, 0x22, 0x0C, 0x0C, 0x85, 0x01]
    let decoded          = expect decodeLzw(encoded)
    let awaited: [10] u8 = [45, 45, 45, 45, 45, 65, 45, 45, 45, 66]
    Swag.require(decoded.count == 10)
    for value, index in decoded
    {
        Swag.require(value == awaited[index])
    }
}

// A stream that ends inside a code is padding rather than a failure, and an undefined code is
// rejected instead of expanding random dictionary memory.
#test
{
    // Nine bits of clear code, then seven bits that cannot complete a code.
    let truncated: [2] u8 = [0x80, 0x0B]
    let padded = expect decodeLzw(truncated)
    Swag.require(padded.isEmpty())

    // A clear code followed by code 259, which no entry defines yet.
    let unknownCode: [3] u8 = [0x80, 0x40, 0xC0]
    var undefinedErrorOutcome: Swag.Error
    discard catch decodeLzw(unknownCode) into undefinedErrorOutcome
    let undefinedError = undefinedErrorOutcome.value()
    Swag.require(undefinedError != null)
}

// A long sequence of growing dictionary entries keeps its prefix on partial input.
#test
{
    const LastCode = 480_u32
    var encoded:       Array!{u8}
    var pending, bits: u32
    for i in LastCode - 254
    {
        let code = i == 0 ? 256_u32 : (i == 1 ? 65 : (i == LastCode - 255 ? 257 : i + 256))
        pending = (pending << 9) | code
        bits    += 9
        while bits >= 8
        {
            bits -= 8
            encoded.add(cast(u8, (pending >> bits) & 255))
        }
    }

    if bits
    {
        encoded.add(cast(u8, (pending << (8 - bits)) & 255))
    }

    let complete = expect decodeLzw(encoded.toSlice())
    let length   = (LastCode - 256) * (LastCode - 255) / 2
    Swag.require(complete.count == length)
    for value in complete
    {
        Swag.require(value == 'A')
    }

    let part     = encoded.count - 16
    let partial  = expect decodeLzw(encoded.toSlice()[until part])
    let prefixes = part * 8 / 9 - 1
    Swag.require(partial.count == prefixes * (prefixes + 1) / 2)
    Swag.require(Slice.equals(partial.toSlice(), complete.toSlice()[until partial.count]))
}

#test
{
    let ascii85 = expect decodeAscii85("z!!~>")
    Swag.require(ascii85.count == 5)
    for value in ascii85
    {
        Swag.require(value == 0)
    }

    // A full group, and a short group whose missing digits are filled with the highest one.
    let group = expect decodeAscii85("!!!!\"~>")
    Swag.require(group.count == 4)
    Swag.require(group[0] == 0 and group[1] == 0 and group[2] == 0 and group[3] == 1)

    let partial = expect decodeAscii85("88/~>")
    Swag.require(partial.count == 2)
    Swag.require(cast(string, partial.toSlice()) == "Hi")

    var terminatorErrorOutcome: Swag.Error
    discard catch decodeAscii85("!~") into terminatorErrorOutcome
    let terminatorError = terminatorErrorOutcome.value()
    Swag.require(terminatorError != null)
    var incompleteErrorOutcome: Swag.Error
    discard catch decodeAscii85("!~>") into incompleteErrorOutcome
    let incompleteError = incompleteErrorOutcome.value()
    Swag.require(incompleteError != null)
}

#test
{
    let encoded: [7] u8 = [2, 'A', 'B', 'C', 254, 'Z', 128]
    let runLength       = expect decodeRunLength(encoded)
    Swag.require(runLength.count == 6)
    Swag.require(cast(string, runLength.toSlice()) == "ABCZZZ")

    let truncated: [3] u8 = [4, 'A', 'B']
    var truncatedErrorOutcome: Swag.Error
    discard catch decodeRunLength(truncated) into truncatedErrorOutcome
    let truncatedError = truncatedErrorOutcome.value()
    Swag.require(truncatedError != null)
}

#test
{
    let hex = expect decodeAsciiHex("48 65 6C 6c 6F>ignored")
    Swag.require(cast(string, hex.toSlice()) == "Hello")

    // An odd trailing digit is completed with a zero.
    let odd = expect decodeAsciiHex("4>")
    Swag.require(odd.count == 1 and odd[0] == 0x40)

    var hexErrorOutcome: Swag.Error
    discard catch decodeAsciiHex("4Z>") into hexErrorOutcome
    let hexError = hexErrorOutcome.value()
    Swag.require(hexError != null)
}

// An image stream carried by LZW reaches the sample decoder expanded.
#test
{
    let encoded: [9] u8 = [0x80, 0x0B, 0x60, 0x50, 0x22, 0x0C, 0x0C, 0x85, 0x01]
    var extra:   Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 5 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /LZWDecode", encoded)

    let content  = "q 5 0 0 2 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.width == 5 and image.height == 2)

    // The decoded samples are 45 45 45 45 45 / 65 45 45 45 66.
    Swag.require(image.pixelColor(0, 0).r == 45)
    Swag.require(image.pixelColor(4, 0).r == 45)
    Swag.require(image.pixelColor(0, 1).r == 65)
    Swag.require(image.pixelColor(4, 1).r == 66)
}

// A Flate stream with a PNG predictor is reconstructed row by row.
#test
{
    // Three rows of four gray samples, each row filtered with the `Up` predictor so every row
    // after the first stores its difference with the one above.
    let filtered: [15] u8 = [
        0, 10, 20, 30, 40,
        2, 1, 1, 1, 1,
        2, 1, 1, 1, 1]

    var zlib: Compress.ZLib
    let packed = expect zlib.compress(filtered)

    var extra: Array!{u8}
    addStreamObject(ref extra, 5, "/Type /XObject /Subtype /Image /Width 4 /Height 3 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode /DecodeParms << /Predictor 15 /Colors 1 /Columns 4 >>", packed.toSlice())

    let content  = "q 4 0 0 3 0 0 cm /Im0 Do Q"
    let document = expect Document.decode(singlePagePdf("/XObject << /Im0 5 0 R >>", cast([..] const u8, content), extra.toSlice()).toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.width == 4 and image.height == 3)

    Swag.require(image.pixelColor(0, 0).r == 10)
    Swag.require(image.pixelColor(3, 0).r == 40)
    Swag.require(image.pixelColor(0, 2).r == 12)
    Swag.require(image.pixelColor(3, 2).r == 42)
}

// The facsimile filter is checked against the exact samples its encoder started from.
//
// The fixture is one Group 4 page written by a reference encoder next to the bitmap it encoded,
// so a single wrong entry in either run table changes a row and is caught here rather than as a
// smudge on a scanned document.
#test
{
    let encoded  = expect File.readAllBytes(guiTestFixturePath("pdf.ccitt-g4.bin"))
    let expected = expect File.readAllBytes(guiTestFixturePath("pdf.ccitt-g4.samples.bin"))

    var params = CcittParameters{k: -1, columns: 64, rows: 48}

    let decoded = expect decodeCcittFax(encoded.toSlice(), params)
    Swag.require(Slice.equals(decoded.toSlice(), expected.toSlice()))

    // `BlackIs1` names the sample value black takes, so the same stream decodes to the complement.
    params.blackIs1 = true
    let inverted = expect decodeCcittFax(encoded.toSlice(), params)
    Swag.require(inverted.count == expected.count)
    for value, index in inverted
    {
        Swag.require(value == ~expected[index])
    }
}

// A stream that ends early still describes an image of the height its dictionary declares, and a
// declared width of zero is a damaged dictionary rather than an empty image.
#test
{
    let encoded = expect File.readAllBytes(guiTestFixturePath("pdf.ccitt-g4.bin"))

    var params = CcittParameters{k: -1, columns: 64, rows: 60}

    let decoded = expect decodeCcittFax(encoded.toSlice(), params)
    Swag.require(decoded.count == 60 * 8)
    for index in 48 * 8 until decoded.count
    {
        Swag.require(decoded[index] == 0xFF)
    }

    params.columns = 0
    var widthErrorOutcome: Swag.Error
    discard catch decodeCcittFax(encoded.toSlice(), params) into widthErrorOutcome
    let widthError = widthErrorOutcome.value()
    Swag.require(widthError != null)
}

// Three complete groups include the maximum 32-bit value and match the spaced stream.
#test
{
    const Packed: [12] u8 = [255, 255, 255, 255, 77, 97, 110, 32, 105, 115, 32, 100]
    let dense  = expect decodeAscii85("<~s8W-!9jqo^BlbD-~>")
    let spaced = expect decodeAscii85("<~s8W-!\n9jqo^\tBlbD-~>")
    Swag.require(Slice.equals(dense.toSlice(), Packed))
    Swag.require(Slice.equals(dense.toSlice(), spaced.toSlice()))

    var outcome: Swag.Error
    discard catch decodeAscii85("<~s8W-\"9jqo^BlbD-~>") into outcome
    Swag.require(outcome.value() is Errors.InvalidFormatError)
}
