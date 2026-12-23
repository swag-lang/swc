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
