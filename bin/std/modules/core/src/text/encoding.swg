#global public
#global namespace Text

using Swag, Core.Errors

// Encodings for text files read and written through Core.Text.
//
// They cover UTF-8, UTF-16, UTF-32 and Windows code page 1252. `Windows1252` is a superset of
// Latin-1 that differs only in `0x80`-`0x9F`, where Latin-1 has unused controls and Windows put
// the quotation marks and dashes an actual document uses.
enum Encoding
{
    Utf8            // Variable width, one to four bytes per character.
    Utf16Le         // Two bytes per unit, least significant first, surrogate pairs above the BMP.
    Utf16Be         // Two bytes per unit, most significant first.
    Utf32Le         // Four bytes per character, least significant first.
    Utf32Be         // Four bytes per character, most significant first.
    Windows1252     // One byte per character, code page 1252.
}

// Returns the length, in bytes, of the byte-order mark of `encoding`, or 0 when it has none.
//
// A byte-order mark is part of the file but not part of the text, so a reader skips exactly this
// many bytes at offset zero and never inside.
func bomLength(encoding: Encoding)->u64
{
    switch #complete encoding
    {
    case .Utf8:              return 3
    case .Utf16Le, .Utf16Be: return 2
    case .Utf32Le, .Utf32Be: return 4
    case .Windows1252:       return 0
    }
}

// Returns the size, in bytes, of one unit of `encoding`, which a chunk boundary must be a multiple of.
//
// UTF-8 and code page 1252 return one because a boundary is decided by the content rather than by
// arithmetic: the first cuts on a lead byte, the second cuts anywhere.
func unitSize(encoding: Encoding)->u64
{
    switch encoding
    {
    case .Utf16Le, .Utf16Be: return 2
    case .Utf32Le, .Utf32Be: return 4
    default: return 1
    }
}

// Returns whether `bytes` starts with the byte-order mark of `encoding`.
func hasBom(bytes: const [..] u8, encoding: Encoding)->bool
{
    let length = bomLength(encoding)
    if not length or bytes.count < length
    {
        return false
    }

    switch encoding
    {
    case .Utf8:    return bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
    case .Utf16Le: return bytes[0] == 0xFF and bytes[1] == 0xFE
    case .Utf16Be: return bytes[0] == 0xFE and bytes[1] == 0xFF
    case .Utf32Le: return bytes[0] == 0xFF and bytes[1] == 0xFE and bytes[2] == 0 and bytes[3] == 0
    case .Utf32Be: return bytes[0] == 0 and bytes[1] == 0 and bytes[2] == 0xFE and bytes[3] == 0xFF
    default:       return false
    }
}

// Number of zero bytes at even and at odd offsets of `bytes`.
//
// This is what separates UTF-16 from a single-byte page when no mark says so: text written in
// UTF-16 is mostly Latin, so every other byte is zero, and which half carries them is the byte
// order. Nothing else produces that pattern at that density.
private func countZeroPositions(bytes: const [..] u8)->{ even: u64, odd: u64 }
{
    var result: #returntype
    const VectorSize = #sizeof(Math.Simd.U8x16)
    let zero  = Math.Simd.splat(0_u8)
    var index = 0_u64
    while bytes.count - index >= VectorSize
    {
        let mask = Math.Simd.bitmask(Math.Simd.load(bytes.buffer + index) == zero)
        result.even += Math.countOnes(mask & 0x5555)
        result.odd  += Math.countOnes(mask & 0xAAAA)
        index       += VectorSize
    }

    while index < bytes.count
    {
        if not bytes[index]
        {
            if index & 1
            {
                result.odd += 1
            }
            else
            {
                result.even += 1
            }
        }

        index += 1
    }

    return result
}

// A probe may end inside the last character of a file. Only a three-byte tail can be
// incomplete, since that is the longest UTF-8 sequence minus one byte.
private func isValidUtf8Prefix(bytes: const [..] u8)->bool
{
    if Utf8.isValid(bytes)
    {
        return true
    }

    let count = bytes.count
    for back in 1_u64 to 4_u64 where back <= count
    {
        let start = count - back
        let lead  = bytes[start]
        var size  = 0_u8
        if lead >= 0xC2 and lead <= 0xDF
        {
            size = 2
        }
        else if lead >= 0xE0 and lead <= 0xEF
        {
            size = 3
        }
        else if lead >= 0xF0 and lead <= 0xF4
        {
            size = 4
        }

        if not size or back >= size
        {
            continue
        }

        if not Utf8.isValid(bytes[until start])
        {
            continue
        }

        var validTail = true
        for offset in 1 until back
        {
            let value = bytes[start + offset]
            if value < 0x80 or value > 0xBF
            {
                validTail = false
                break
            }

            // The second byte excludes overlong forms, surrogates, and values past MaxRune.
            if offset == 1 and
               ((lead == 0xE0 and value < 0xA0) or
                (lead == 0xED and value > 0x9F) or
                (lead == 0xF0 and value < 0x90) or
                (lead == 0xF4 and value > 0x8F))
            {
                validTail = false
                break
            }
        }

        if validTail
        {
            return true
        }
    }

    return false
}

// Decides how `probe` spells its characters.
//
// A byte-order mark answers on its own. Without one the content decides, in the order a wrong
// answer costs the most: valid UTF-8 stays UTF-8, since ASCII is valid UTF-8 and that is the
// overwhelming case; the zero-byte pattern of Latin text in UTF-16 is unmistakable; and what is
// left is read through code page 1252, which accepts every byte and therefore never fails.
//
// Pass the beginning of the file, a few kilobytes at most: a longer probe answers no better and a
// shorter one can miss the first non-ASCII character. Deciding is not the same as accepting — a
// binary file also gets an answer here, so ask [[Core.Text.looksLikeText]] before showing it.
func detectEncoding(probe: const [..] u8)->Encoding
{
    // UTF-32 LE opens with the two bytes of UTF-16 LE, so it has to be tested first.
    for candidate in [Encoding.Utf32Le, .Utf32Be, .Utf8, .Utf16Le, .Utf16Be] where hasBom(probe, candidate)
    {
        return candidate
    }

    // A null byte is perfectly valid UTF-8, so validity alone would claim every UTF-16 file: what
    // separates them is that text written in UTF-8 never spells a null character at all.
    let zeros = countZeroPositions(probe)
    let total = zeros.even + zeros.odd
    if not total and isValidUtf8Prefix(probe)
    {
        return .Utf8
    }

    // One embedded NUL in a short byte string supplies no repeating code-unit pattern.
    if total >= 2 and total * 4 >= probe.count
    {
        if zeros.odd > zeros.even * 4
        {
            return .Utf16Le
        }

        if zeros.even > zeros.odd * 4
        {
            return .Utf16Be
        }
    }

    return .Windows1252
}

// Characters code page 1252 puts where Latin-1 leaves unused controls, `0x80` through `0x9F`.
private const Windows1252Supplement: [32] rune = [
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178]

// Returns whether code page 1252 represents `value` and, when it does, the encoded byte.
private func windows1252Byte(value: rune)->{found: bool, byte: u8}
{
    if value <= 0x7F or 0xA0 <= value and value <= 0xFF
    {
        return {found: true, byte: cast(u8, value)}
    }

    for codepoint, index in Windows1252Supplement where codepoint == value
    {
        return {found: true, byte: cast(u8, 0x80 + index)}
    }

    return {found: false, byte: 0}
}

private func append16(output: *Array!{u8}, value: u16, littleEndian: bool)
{
    if littleEndian
    {
        output.add(cast(u8, value & 0xFF))
        output.add(cast(u8, value >> 8))
    }
    else
    {
        output.add(cast(u8, value >> 8))
        output.add(cast(u8, value & 0xFF))
    }
}

private func append32(output: *Array!{u8}, value: u32, littleEndian: bool)
{
    if littleEndian
    {
        output.add(cast(u8, value & 0xFF))
        output.add(cast(u8, (value >> 8) & 0xFF))
        output.add(cast(u8, (value >> 16) & 0xFF))
        output.add(cast(u8, value >> 24))
    }
    else
    {
        output.add(cast(u8, value >> 24))
        output.add(cast(u8, (value >> 16) & 0xFF))
        output.add(cast(u8, (value >> 8) & 0xFF))
        output.add(cast(u8, value & 0xFF))
    }
}

// Encodes valid UTF-8 text into `encoding` and returns an owned byte array.
//
// `includeBom` writes the encoding's byte-order mark when it has one; Windows-1252 has no mark.
// The input must be well-formed UTF-8. The method fails with [[Core.Errors.InvalidFormatError]]
// for malformed input or when Windows-1252 cannot represent a rune; it never substitutes or
// drops a character.
func encode(text: string, encoding: Encoding, includeBom = false)->Array!{u8} fail
{
    let source = cast(const [..] u8, text)
    if not Utf8.isValid(source)
    {
        fail InvalidFormatError{"text is not valid UTF-8"}
    }

    var result: Array!{u8}
    if includeBom
    {
        switch encoding
        {
        case .Utf8:
            result.add(0xEF)
            result.add(0xBB)
            result.add(0xBF)

        case .Utf16Le:
            result.add(0xFF)
            result.add(0xFE)

        case .Utf16Be:
            result.add(0xFE)
            result.add(0xFF)

        case .Utf32Le:
            result.add(0xFF)
            result.add(0xFE)
            result.add(0)
            result.add(0)

        case .Utf32Be:
            result.add(0)
            result.add(0)
            result.add(0xFE)
            result.add(0xFF)

        case .Windows1252:
            break
        }
    }

    switch #complete encoding
    {
    case .Utf8:
        result.add(source)

    case .Windows1252:
        for value in Unicode.fromUtf8(source)
        {
            let encoded = windows1252Byte(value)
            if not encoded.found
            {
                fail InvalidFormatError{"text contains a rune that Windows-1252 cannot encode"}
            }

            result.add(encoded.byte)
        }

    case .Utf16Le, .Utf16Be:
        let littleEndian = encoding == .Utf16Le
        for value in Unicode.fromUtf8(source)
        {
            var units: [2] u16
            let count = Utf16.encodeRune(units, value)
            for index in count
            {
                append16(&result, units[index], littleEndian)
            }
        }

    case .Utf32Le, .Utf32Be:
        let littleEndian = encoding == .Utf32Le
        for value in Unicode.fromUtf8(source)
        {
            append32(&result, cast(u32, value), littleEndian)
        }
    }

    return result
}

// Returns the character one code page 1252 byte spells.
func windows1252Rune(value: u8)->rune
{
    if value >= 0x80 and value <= 0x9F
    {
        return Windows1252Supplement[value - 0x80]
    }

    return cast(rune, value)
}

private func decodeWindows1252(bytes: const [..] u8)->String
{
    const VectorSize = #sizeof(Math.Simd.U8x16)
    var result: String
    result.reserve(bytes.count * 3 + 1)
    let destination = unwrap result.buffer
    var written     = 0_u64
    var offset      = 0_u64
    while offset < bytes.count
    {
        let length = Math.min(VectorSize, bytes.count - offset)
        if length == VectorSize
        {
            let block = Math.Simd.load(bytes.buffer + offset)
            if not Math.Simd.bitmask(block)
            {
                Math.Simd.store(destination + written, block)
                written += length
                offset  += length
                continue
            }

            // Outside the Windows-1252 supplement, every high byte maps to its Latin-1 code point.
            if Math.Simd.allTrue(block >= Math.Simd.splat(0xA0_u8))
            {
                let lead = (block >> 6) | Math.Simd.splat(0xC0_u8)
                let tail = (block & Math.Simd.splat(0x3F_u8)) | Math.Simd.splat(0x80_u8)
                Math.Simd.store(destination + written, Math.Simd.interleaveLow(lead, tail))
                Math.Simd.store(destination + written + VectorSize, Math.Simd.interleaveHigh(lead, tail))
                written += 2 * length
                offset  += length
                continue
            }
        }

        for index in length
        {
            let byte = bytes[offset + index]
            if Latin1.isAscii(byte)
            {
                destination[written] = byte
                written += 1
            }
            else
            {
                written += Utf8.encodeRune(Swag.makeSlice(destination + written, 4), windows1252Rune(byte))
            }
        }

        offset += length
    }

    destination[written] = 0
    result.length        = written
    return result
}

// Converts `bytes` to UTF-8, reading them as `encoding` spells characters.
//
// `bytes` must start and end on a character boundary; [[Core.FileStream.readTextChunk]] is what
// guarantees that while streaming. A byte-order mark at the head is content here and is not
// removed: the caller knows whether it is reading offset zero.
//
// Nothing fails. A malformed sequence becomes the replacement character, because a viewer that
// refuses a whole file over one bad byte in the middle is less useful than one that shows the bad
// byte where it is.
func decode(bytes: const [..] u8, encoding: Encoding)->String
{
    if not bytes.count
    {
        return {}
    }

    // Reorders complete big-endian UTF-16 units into native-endian storage.
    func decodeUtf16BeUnits(bytes: const [..] u8)->Array!{u16}
    {
        const SwapBytes = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
        var result: #returntype
        result.resize(bytes.count / 2)
        let source      = bytes.buffer
        let destination = result.storage()
        var offset      = 0_u64

        #static if not BIG_ENDIAN
        {
            while offset + 8 <= result.count
            {
                Math.Simd.store(destination + offset,
                                cast #bit(Math.Simd.U16x8, Math.Simd.shuffle(Math.Simd.load(source + 2 * offset), SwapBytes)))
                offset += 8
            }
        }

        while offset < result.count
        {
            destination[offset] = Math.make16(source[2 * offset], source[2 * offset + 1])
            offset += 1
        }

        return result
    }

    // Reorders complete big-endian UTF-32 units into native-endian rune storage.
    func decodeUtf32BeRunes(bytes: const [..] u8)->Array!{rune}
    {
        const SwapBytes = cast(Math.Simd.U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
        var result: #returntype
        result.resize(bytes.count / 4)
        let source      = bytes.buffer
        let destination = result.storage()
        var offset      = 0_u64

        #static if not BIG_ENDIAN
        {
            while offset + 4 <= result.count
            {
                Math.Simd.store(cast([*] u8, (destination + offset)),
                                Math.Simd.shuffle(Math.Simd.load(source + 4 * offset), SwapBytes))
                offset += 4
            }
        }

        while offset < result.count
        {
            let unit = source + 4 * offset
            destination[offset] = cast(rune, Math.make32(unit[0], unit[1], unit[2], unit[3]))
            offset += 1
        }

        return result
    }

    switch #complete encoding
    {
    case .Utf8:
        if Utf8.isValid(bytes)
        {
            return String.from(cast(string, bytes))
        }

        return Utf8.fromUnicode(Unicode.fromUtf8(bytes).toSlice())

    case .Windows1252:
        return decodeWindows1252(bytes)

    case .Utf16Le:
        #static if BIG_ENDIAN
        {
            var units: Array!{u16}
            units.resize(bytes.count / 2)
            for i in units.count
            {
                units[i] = Math.make16(bytes.buffer[2 * i + 1], bytes.buffer[2 * i])
            }

            return Utf8.fromUtf16(units.toSlice())
        }

        #static if not BIG_ENDIAN
        {
            return Utf8.fromUtf16(Swag.makeSlice(cast(const [*] u16, bytes.buffer), bytes.count / 2))
        }

    case .Utf16Be:
        let units = decodeUtf16BeUnits(bytes)
        return Utf8.fromUtf16(units.toSlice())

    case .Utf32Le:
        #static if BIG_ENDIAN
        {
            var runes: Array!{rune}
            runes.resize(bytes.count / 4)
            for i in runes.count
            {
                let unit = bytes.buffer + 4 * i
                runes[i] = cast(rune, Math.make32(unit[3], unit[2], unit[1], unit[0]))
            }

            return Utf8.fromUnicode(runes.toSlice())
        }

        #static if not BIG_ENDIAN
        {
            return Utf8.fromUnicode(Swag.makeSlice(cast(const [*] rune, bytes.buffer), bytes.count / 4))
        }

    case .Utf32Be:
        let runes = decodeUtf32BeRunes(bytes)
        return Utf8.fromUnicode(runes.toSlice())
    }
}

// Returns whether `probe`, read as `encoding`, is text a reader should be shown.
//
// Every byte means something under code page 1252 and half of them mean something under UTF-16, so
// a decoder alone never says no — an executable decodes into thousands of characters. What
// separates text from a binary that happens to decode is the control characters: a document uses
// tab, line feed, form feed and carriage return and nothing else below `0x20`, and it never
// contains a null character at all. Invalid UTF-8 sequences also disqualify a UTF-8 probe, though
// an incomplete character at the very end is allowed because the probe may be a file prefix.
func looksLikeText(probe: const [..] u8, encoding: Encoding)->bool
{
    if not probe.count
    {
        return true
    }

    if encoding == .Utf8 and not isValidUtf8Prefix(probe)
    {
        return false
    }

    let text = decode(probe, encoding)
    if text.isEmpty()
    {
        return false
    }

    var controls = 0_u64
    for c in text
    {
        if not c
        {
            return false
        }

        if c < 0x20 and c != '\t' and c != '\n' and c != '\r' and c != 0x0C
        {
            controls += 1
        }
    }

    // One in twenty is already generous for a document and far below what any binary reaches.
    return controls * 20 <= text.length
}
