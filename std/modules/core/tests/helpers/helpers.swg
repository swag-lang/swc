#global #[Swag.StrictSafety]
#global internal

using Swag

// Returns the module's test root for test cases stored under cases/<type>.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases")
    return ""
}

// Decodes an even-length hexadecimal literal, so a test states a vector as its specification prints it.
func hexBytes(text: string)->Array!{u8}
{
    Swag.require(text.count % 2 == 0, "a hexadecimal literal needs two digits per byte")

    var result: #returntype
    result.reserve(text.count / 2)
    for i in text.count / 2
    {
        let high = Latin1.hexValue(text[i * 2])
        let low  = Latin1.hexValue(text[i * 2 + 1])
        Swag.require(high != 0xFF and low != 0xFF, "a hexadecimal literal holds another character")
        result.add((high << 4) | low)
    }

    return result
}

// Fills `buffer` with bytes whose period is the full 256 when `factor` is odd.
func fillBytePattern(buffer: [..] u8, factor = 37_u64, start = 11_u64)
{
    for index in buffer.count
    {
        buffer[index] = cast(u8, (index * factor + start) & 0xFF)
    }
}

// Returns the bytes of the words of a digest, most significant first, as its specification prints them.
func digestBytes!{W}(words: [..] const W)->Array!{u8}
{
    var result: #returntype
    for word in words
    {
        for byte in #sizeof(W)
        {
            result.add(Math.byteAt(word, #sizeof(W) - 1 - byte))
        }
    }

    return result
}

// Returns whether `value` equals `expected` through its operator, its count, and its views.
func isExactString(value: String, expected: string)->bool
{
    let text = value.toString()
    return value == expected and
           value.count == expected.count and
           value.toSlice().count == expected.count and
           text.count == expected.count and
           Slice.equals(cast([..] const u8, text), cast([..] const u8, expected))
}
