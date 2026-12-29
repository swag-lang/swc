#global #[Swag.StrictSafety]
#global private

using Swag

func assertStringArray(values: Array!{string}, expected: [..] const string)->bool => Slice.equals(values.toSlice(), expected)

#test
{
    Swag.require(Tokenize.eatQuotes("\"core\"") == "core")
    Swag.require(Tokenize.eatQuotes("\"core") == "\"core")
    Swag.require(Tokenize.eatQuotes("c") == "c")

    Swag.require(Tokenize.eatCount("core", 0) == "core")
    Swag.require(Tokenize.eatCount("core", 2) == "re")
    Swag.require(Tokenize.eatCount("core", 99) == "")

    Swag.require(Tokenize.eatSpaces(" \t\r\ncore") == "core")
    Swag.require(Tokenize.eatSpaces("\u0085core") == "core")
    Swag.require(Tokenize.eatSpaces("\u00A0core") == "core")
    Swag.require(Tokenize.eatSpaces("core") == "core")

    Swag.require(Tokenize.prefixToWhitespace("core value") == "core")
    Swag.require(Tokenize.prefixToWhitespace("caf\u00E9\u00A0value") == "caf\u00E9")
    Swag.require(Tokenize.alphanumericPrefix("abc123!?") == "abc123")
    Swag.require(Tokenize.alphanumericPrefix("caf\u00E942!?") == "caf\u00E942")

    Swag.require(Tokenize.sliceToDelimiter("a,b,c", ','_u8) == "a,")
    Swag.require(Tokenize.sliceToDelimiter("a,b,c", ','_u8, includeDelimiter: false) == "a")
    Swag.require(Tokenize.sliceToDelimiter("a,b,c", ','_u8, startByteIndex: 2) == "b,")
    Swag.require(Tokenize.sliceToDelimiter("abc", ','_u8) == "abc")
    Swag.require(Tokenize.sliceToDelimiter("abc", ','_u8, startByteIndex: 3) == "")
}

#test
{
    let lines = Tokenize.splitLines("alpha\r\nbeta\ngamma\rdelta")
    let expected: [4] string = ["alpha", "beta", "gamma", "delta"]
    Swag.require(assertStringArray(lines, expected))

    // CRLF crosses the first 16-byte vector and must still count as one line break.
    let withBlanks = Tokenize.splitLines("0123456789abcde\r\n\r\nbeta\n")
    Swag.require(assertStringArray(withBlanks, ["0123456789abcde", "", "beta"]))
    Swag.require(assertStringArray(Tokenize.splitLines("\r\nalpha\r\r\n"), ["", "alpha", ""]))
    Swag.require(Tokenize.splitLines("").isEmpty())
}

#test
{
    let bytes = Tokenize.split("alpha,beta,gamma", ','_u8, maxSplit: 2)
    let expected: [3] string = ["alpha", "beta", "gamma"]
    Swag.require(assertStringArray(bytes, expected))
    let withEmpty = Tokenize.split("alpha,,beta,gamma", ','_u8, maxSplit: 2)
    Swag.require(assertStringArray(withEmpty, ["alpha", "beta,gamma"]))

    let byString = Tokenize.split("left::middle::right", "::", maxSplit: 1)
    let expectedString: [2] string = ["left", "middle::right"]
    Swag.require(assertStringArray(byString, expectedString))
}

#test
{
    let bytes = Tokenize.split(",alpha,,beta,", ','_u8, removeEmpty: false)
    let expectedBytes: [5] string = ["", "alpha", "", "beta", ""]
    Swag.require(assertStringArray(bytes, expectedBytes))

    let byString = Tokenize.split("::alpha::::beta::", "::", removeEmpty: false)
    let expectedString: [5] string = ["", "alpha", "", "beta", ""]
    Swag.require(assertStringArray(byString, expectedString))

    let byRune = Tokenize.split("|alpha||beta|", '|'_rune, removeEmpty: false)
    let expectedRune: [5] string = ["", "alpha", "", "beta", ""]
    Swag.require(assertStringArray(byRune, expectedRune))
}

#test
{
    let byteKeep = Tokenize.split("", ','_u8, removeEmpty: false)
    Swag.require(byteKeep.count == 1 and byteKeep[0] == "")
    Swag.require(Tokenize.split("", ','_u8).isEmpty())

    let stringKeep = Tokenize.split("", "", removeEmpty: false)
    Swag.require(stringKeep.count == 1 and stringKeep[0] == "")
    Swag.require(Tokenize.split("", "").isEmpty())
    const Unsplit: [1] string = ["core"]
    Swag.require(assertStringArray(Tokenize.split("core", ""), Unsplit))

    const Separators: [2] rune = [','_rune, ';'_rune]
    let runeSetKeep = Tokenize.splitAny("", Separators, removeEmpty: false)
    Swag.require(runeSetKeep.count == 1 and runeSetKeep[0] == "")
    Swag.require(Tokenize.splitAny("", Separators).isEmpty())
}

#test
{
    let byRune = Tokenize.split("é🙂🙂x", '🙂'_rune, removeEmpty: false)
    let expectedRune: [3] string = ["é", "", "x"]
    Swag.require(assertStringArray(byRune, expectedRune))

    let separators:  [2] rune   = ['🙂', 'ü']
    let byAny = Tokenize.splitAny("éone🙂🙂twoü", separators, removeEmpty: false)
    let expectedAny: [4] string = ["éone", "", "two", ""]
    Swag.require(assertStringArray(byAny, expectedAny))
}

// Byte searches may match inside a UTF-8 character, even beyond one vector of input.
#test
{
    const Source = "0123456789abcdeféxyz0123456789abcdef"
    let split = Tokenize.split(Source, 0xA9_u8)
    Swag.require(assertStringArray(split, [Source[until 17], "xyz0123456789abcdef"]))
    Swag.require(Tokenize.sliceToDelimiter(Source, 0xA9_u8) == Source[until 18])
    Swag.require(Tokenize.sliceToDelimiter(Source, 0xA9_u8, includeDelimiter: false) == Source[until 17])

    let words = Tokenize.split("0123456789abcdefabABleftAB", "AB", removeEmpty: false)
    Swag.require(assertStringArray(words, ["0123456789abcdefab", "left", ""]))
}
