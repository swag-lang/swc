#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

func base64Reference(bytes: [..] const u8)->String
{
    const Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    var result: #returntype
    var index = 0_u64
    while index + 3 <= bytes.count
    {
        let group = (cast(u32, bytes[index]) << 16) | (cast(u32, bytes[index + 1]) << 8) | bytes[index + 2]
        result.append(Alphabet[group >> 18])
        result.append(Alphabet[(group >> 12) & 63])
        result.append(Alphabet[(group >> 6) & 63])
        result.append(Alphabet[group & 63])
        index += 3
    }

    if bytes.count - index == 1
    {
        let group = cast(u32, bytes[index]) << 16
        result.append(Alphabet[group >> 18])
        result.append(Alphabet[(group >> 12) & 63])
        result.append('='_u8)
        result.append('='_u8)
    }
    else if bytes.count - index == 2
    {
        let group = (cast(u32, bytes[index]) << 16) | (cast(u32, bytes[index + 1]) << 8)
        result.append(Alphabet[group >> 18])
        result.append(Alphabet[(group >> 12) & 63])
        result.append(Alphabet[(group >> 6) & 63])
        result.append('='_u8)
    }

    return result
}

// Encoding covers every padding shape, and decoding reads its own output back.
#test
{
    Swag.require(Base64.encode(cast([..] const u8, "")).isEmpty())
    Swag.require(Base64.encode(cast([..] const u8, "f")) == "Zg==")
    Swag.require(Base64.encode(cast([..] const u8, "fo")) == "Zm8=")
    Swag.require(Base64.encode(cast([..] const u8, "foo")) == "Zm9v")
    Swag.require(Base64.encode(cast([..] const u8, "foob")) == "Zm9vYg==")
    Swag.require(Base64.encode(cast([..] const u8, "fooba")) == "Zm9vYmE=")
    Swag.require(Base64.encode(cast([..] const u8, "foobar")) == "Zm9vYmFy")

    let bytes = expect Base64.decode("Zm9vYmFy")
    Swag.require(cast(string, bytes.toSlice()) == "foobar")
}

// Decoding accepts the forms real documents carry: padding, no padding, the URL-safe alphabet,
// and embedded white space.
#test
{
    Swag.require(cast(string, (expect Base64.decode("Zm9vYg==")).toSlice()) == "foob")
    Swag.require(cast(string, (expect Base64.decode("Zm9vYg")).toSlice()) == "foob")
    Swag.require(cast(string, (expect Base64.decode("Zm9v\r\n YmFy")).toSlice()) == "foobar")

    // `+/` and `-_` spell the same two sextets.
    let standard = expect Base64.decode("+/8=")
    let urlSafe  = expect Base64.decode("-_8")
    Swag.require(standard.count == 2 and urlSafe.count == 2)
    Swag.require(standard[0] == urlSafe[0] and standard[1] == urlSafe[1])
}

// Malformed input is reported rather than decoded into something else.
#test
{
    var badCharacterOutcome: Swag.Error
    discard catch Base64.decode("Zm9v!") into badCharacterOutcome
    let badCharacter = badCharacterOutcome.value()
    Swag.require(badCharacter != null)
    var truncatedOutcome: Swag.Error
    discard catch Base64.decode("Z") into truncatedOutcome
    let truncated = truncatedOutcome.value()
    Swag.require(truncated != null)
    var afterPaddingOutcome: Swag.Error
    discard catch Base64.decode("Zg==Zg") into afterPaddingOutcome
    let afterPadding = afterPaddingOutcome.value()
    Swag.require(afterPadding != null)

    var missingPaddingOutcome: Swag.Error
    discard catch Base64.decode("Zg=") into missingPaddingOutcome
    let missingPadding = missingPaddingOutcome.value()
    Swag.require(missingPadding != null)
    var excessPaddingOutcome: Swag.Error
    discard catch Base64.decode("Zm9v=") into excessPaddingOutcome
    let excessPadding = excessPaddingOutcome.value()
    Swag.require(excessPadding != null)
    var misplacedPaddingOutcome: Swag.Error
    discard catch Base64.decode("Z=g=") into misplacedPaddingOutcome
    let misplacedPadding = misplacedPaddingOutcome.value()
    Swag.require(misplacedPadding != null)

    var lowTailBitsOutcome: Swag.Error
    discard catch Base64.decode("Zh") into lowTailBitsOutcome
    Swag.require(lowTailBitsOutcome.value() is Errors.InvalidFormatError)

    var lowFinalBitsOutcome: Swag.Error
    discard catch Base64.decode("Zm9") into lowFinalBitsOutcome
    Swag.require(lowFinalBitsOutcome.value() is Errors.InvalidFormatError)
}

// Output limits cap reserve and every scalar/vector append while preserving whitespace support.
#test
{
    let exact = expect Base64.decode("Zm9v\r\nYmFy", 6)
    Swag.require(cast(string, exact.toSlice()) == "foobar")

    var scalarOutcome: Swag.Error
    discard catch Base64.decode("Zm9v\r\nYmFy", 5) into scalarOutcome
    Swag.require(scalarOutcome.value() is Errors.UnsupportedFormatError)

    var raw: [24] u8
    for index in raw.count
    {
        raw[index] = cast(u8, ((index * 17 + 3) & 0xFF))
    }

    let rawSlice    = Swag.makeSlice(ref raw[0], raw.count)
    let encoded     = Base64.encode(rawSlice)
    let exactVector = expect Base64.decode(encoded.toString(), 24)
    Swag.require(Memory.compare(ref raw[0], exactVector.storage(), raw.count) == 0)

    var vectorOutcome: Swag.Error
    discard catch Base64.decode(encoded.toString(), 23) into vectorOutcome
    Swag.require(vectorOutcome.value() is Errors.UnsupportedFormatError)
}

// Every short tail crosses the 12/16-byte packed boundaries and round-trips
// against an independent scalar encoder.
#test
{
    var input: [129] u8
    for i in 129
    {
        input[i] = cast(u8, ((i * 73 + 19) & 0xFF))
    }

    for length in 130
    {
        let expected = base64Reference(input[until length])
        let encoded  = Base64.encode(input[until length])
        Swag.require(encoded == expected)
        let decoded = expect Base64.decode(encoded)
        Swag.require(Slice.equals(decoded.toSlice(), input[until length]))
    }

    let spaced = expect Base64.decode("QUJDREVGR0hJSktM\r\nTU5PUA==")
    Swag.require(cast(string, spaced.toSlice()) == "ABCDEFGHIJKLMNOP")
    let urlSafe = expect Base64.decode("LS0tX19fLS0tX19fLS0tX19f")
    Swag.require(cast(string, urlSafe.toSlice()) == "---___---___---___")
}

// An invalid byte in any lane of a later SIMD block falls back to strict scalar validation.
#test
{
    const Encoded = "QUJDREVGR0hJSktMTU5PUFFSU1RVVldY"
    Swag.require(Encoded.count == 32)

    for lane in 16
    {
        var corrupted = String.from(Encoded)
        corrupted[16 + lane] = '!'

        var error: Swag.Error
        discard catch Base64.decode(corrupted.toString()) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}

// Both alphabets may occur in vector blocks and around whitespace and optional padding.
#test
{
    const Padded   = "-___-___-___-___+///+///+///+///-w=="
    const Folded   = " \t-___-___-___-___\r\n+///+///+///+///\v\f-w==\t"
    const Unpadded = "-___-___-___-___+///+///+///+///-w"
    var expected: [25] u8
    for index in expected.count
    {
        expected[index] = index % 3 == 0 ? 0xFB : 0xFF
    }

    for text in [Padded, Folded, Unpadded]
    {
        let decoded = expect Base64.decode(text, expected.count)
        Swag.require(Slice.equals(decoded.toSlice(), expected))

        var outcome: Swag.Error
        discard catch Base64.decode(text, expected.count - 1) into outcome
        Swag.require(outcome.value() is Errors.UnsupportedFormatError)
    }
}

// Invalid bytes still fail when they appear after a valid vector block.
#test
{
    const Encoded  = "QUJDREVGR0hJSktMTU5PUFFSU1RVVldY"
    const Accepted = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/-_= \t\n\v\f\r"
    for code in 256
    {
        let value = cast(u8, code)
        if Utf8.indexOf(Accepted, cast(rune, value)) != Swag.U64.Max
        {
            continue
        }

        var corrupted = String.from(Encoded)
        corrupted[16 + (code & 15)] = value
        var error: Swag.Error
        discard catch Base64.decode(corrupted.toString()) into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}

// Unaligned SIMD blocks spell all 64 characters and keep exact padding across block boundaries.
#test
{
    const Spectrum: [?] u8 = [
        0x55_u8, 0x00, 0x10, 0x83, 0x10, 0x51, 0x87, 0x20, 0x92, 0x8B, 0x30, 0xD3, 0x8F,
        0x41, 0x14, 0x93, 0x51, 0x55, 0x97, 0x61, 0x96, 0x9B, 0x71, 0xD7, 0x9F, 0x82,
        0x18, 0xA3, 0x92, 0x59, 0xA7, 0xA2, 0x9A, 0xAB, 0xB2, 0xDB, 0xAF, 0xC3, 0x1C,
        0xB3, 0xD3, 0x5D, 0xB7, 0xE3, 0x9E, 0xBB, 0xF3, 0xDF, 0xBF, 0xAA, 0xF5]
    const Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    let culture  = Globalization.currentCulture()
    let previous = culture.numberFormat
    defer culture.numberFormat = previous
    culture.numberFormat = Globalization.CultureInfo.fromName("fr-FR").numberFormat

    let full = Base64.encode(Spectrum[1 until 49])
    Swag.require(full == Alphabet)
    for length in [11_u64, 12, 13, 14, 15, 16, 17, 18, 47, 48, 49, 50]
    {
        let source   = Spectrum[1 until 1 + length]
        let expected = base64Reference(source)
        let encoded  = Base64.encode(source)
        Swag.require(encoded == expected)
    }
}
