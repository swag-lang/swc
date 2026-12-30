#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Text

using Swag, Core.Errors

internal const Utf8Bom = "\uFEFF"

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

// Returns the bytes of the byte-order mark of `encoding`, which are none for code page 1252.
private func byteOrderMark(encoding: Encoding)->[..] const u8
{
    const Utf16LeMark: [?] u8 = [0xFF, 0xFE]
    const Utf16BeMark: [?] u8 = [0xFE, 0xFF]
    const Utf32LeMark: [?] u8 = [0xFF, 0xFE, 0, 0]
    const Utf32BeMark: [?] u8 = [0, 0, 0xFE, 0xFF]

    switch #complete encoding
    {
    case .Utf8:        return Utf8Bom
    case .Utf16Le:     return Utf16LeMark
    case .Utf16Be:     return Utf16BeMark
    case .Utf32Le:     return Utf32LeMark
    case .Utf32Be:     return Utf32BeMark
    case .Windows1252: return ""
    }
}

// Returns the length, in bytes, of the byte-order mark of `encoding`, or 0 when it has none.
//
// A byte-order mark is part of the file but not part of the text, so a reader skips exactly this
// many bytes at offset zero and never inside.
func bomLength(encoding: Encoding)->u64 => byteOrderMark(encoding).count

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
func hasBom(bytes: [..] const u8, encoding: Encoding)->bool
{
    let mark = byteOrderMark(encoding)
    return mark.count and bytes.count >= mark.count and Slice.equals(bytes[until mark.count], mark)
}

// Number of zero bytes at even and at odd offsets of `bytes`.
//
// This is what separates UTF-16 from a single-byte page when no mark says so: text written in
// UTF-16 is mostly Latin, so every other byte is zero, and which half carries them is the byte
// order. Nothing else produces that pattern at that density.
internal func countZeroPositions(bytes: [..] const u8)->struct { even: u64, odd: u64 }
{
    var result: #returntype
    const VectorSize = #sizeof(Math.Simd.U8x16)
    let zero  = Math.Simd.splat(0_u8)
    var index = 0_u64
    while bytes.count - index >= VectorSize
    {
        let mask = Math.Simd.bitmask(Slice.loadAt!{Math.Simd.U8x16}(bytes, index) == zero)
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

// A probe may end inside the last character of a file.
private func isValidUtf8Prefix(bytes: [..] const u8)->bool
{
    let valid = Utf8.validPrefixLength(bytes)
    return valid == bytes.count or Utf8.isTruncatedSequence(bytes[valid to])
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
func detectEncoding(probe: [..] const u8)->Encoding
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

#[Swag.Inline]
private func windows1252Slot(value: u32)->u32 => (value ^ (value >> 8)) & 0xFF

private const Windows1252Reverse = #run
{
    var table: [256] u8
    for codepoint, index in Windows1252Supplement
    {
        let slot = windows1252Slot(cast(u32, codepoint))
        Swag.require(not table[slot])
        table[slot] = cast(u8, 0x80 + index)
    }

    return table
}

// Transcodes validated UTF-8 directly to the single-byte result.
private func encodeWindows1252(source: [..] const u8)->Array!{u8} fail
{
    var result: #returntype
    #[Swag.Trusted("The conversion writes the bytes that it counts, and the others leave the array before anything reads them")]
    {
        result.truncate(try encodeWindows1252(result.emplaceSlice(source.count), source))
    }

    return result
}

// Writes the result in `target`, which has the size of `source`, and returns the number of bytes written.
private func encodeWindows1252(target: [..] u8, source: [..] const u8)->u64 fail
{
    var input   = source
    var written = 0_u64

    const VectorSize = #sizeof(Math.Simd.U8x16)
    while input.count
    {
        if input.count >= VectorSize
        {
            let block = Slice.loadAt!{Math.Simd.U8x16}(input)
            let mask  = Math.Simd.bitmask(block)
            if not (mask & 1)
            {
                // The target has room for the whole block. The next output overwrites
                // any bytes after its ASCII prefix.
                Slice.storeAt(target, written, block)
                let ascii = mask ? cast(u64, Swag.trailingZeros(mask)) : VectorSize
                input   = input[ascii to]
                written += ascii
                continue
            }

            #static if not BIG_ENDIAN
            {
                if mask == 0xFFFF
                {
                    let pairs = cast #bit(Math.Simd.U16x8, block)
                    if Math.Simd.allTrue((pairs & Math.Simd.splat(0xFE_u16)) == Math.Simd.splat(0xC2_u16))
                    {
                        // The preceding validation guarantees continuation bytes in the odd lanes.
                        let values = ((pairs & Math.Simd.splat(1_u16)) << 6) |
                                     ((pairs >> 8) & Math.Simd.splat(0x3F_u16)) | Math.Simd.splat(0x80_u16)
                        if Math.Simd.allTrue(values >= Math.Simd.splat(0xA0_u16))
                        {
                            let signed = cast #bit(Math.Simd.S16x8, values)
                            Slice.storeAt(target, written, cast #bit(Math.Simd.U64x2, Math.Simd.packUnsigned(signed, signed))[0])
                            input   = input[VectorSize to]
                            written += 8
                            continue
                        }
                    }
                }
            }
        }

        let {c, eat} = Utf8.decodeValidRune(input)
        if c <= 0x7F or 0xA0 <= c and c <= 0xFF
        {
            target[written] = cast(u8, c)
        }
        else
        {
            let byte = Windows1252Reverse[windows1252Slot(c)]
            if not byte or cast(u32, Windows1252Supplement[byte - 0x80]) != c
            {
                fail InvalidFormatError{"text contains a rune that Windows-1252 cannot encode"}
            }

            target[written] = byte
        }

        written += 1
        input   = input[eat to]
    }

    return written
}

// Appends the bytes of one unit in the requested order, whatever the order of the host.
private func appendUnit!{T}(output: *Array!{u8}, value: T, littleEndian: bool)
{
    for index in #sizeof(T)
    {
        let byte = littleEndian ? index : #sizeof(T) - 1 - index
        output.add(cast(u8, (value >> cast(u32, 8 * byte)) & 0xFF))
    }
}

#[Swag.Inline]
private func storeFourTextRunes!{Unit, Swapped: bool, Supplementary: bool}(target: [..] Unit, index: u64, values: Math.Simd.U32x4)
{
    #static if Unit == u32
    {
        Slice.storeAt(target, index, Swapped ? Swag.byteSwap(values) : values)
    }
    else if Supplementary
    {
        let payload = values - Math.Simd.splat(0x10000_u32)
        let first   = (payload >> 10) | Math.Simd.splat(0xD800_u32)
        let last    = ((payload & Math.Simd.splat(0x3FF_u32)) | Math.Simd.splat(0xDC00_u32)) << 16
        let words   = cast #bit(Math.Simd.U16x8, first | last)
        Slice.storeAt(target, index, Swapped ? Swag.byteSwap(words) : words)
    }
    else
    {
        let signed = cast #bit(Math.Simd.S32x4, values)
        let words  = Math.Simd.packUnsigned(signed, signed)
        let native = Swapped ? Swag.byteSwap(words) : words
        Slice.storeAt(target, index, cast #bit(Math.Simd.U64x2, native)[0])
    }
}

// Appends validated UTF-8 as UTF-16 or UTF-32 on a little-endian host.
private func appendWideUtf8!{Unit, Swapped: bool}(output: *Array!{u8}, source: [..] const u8)
{
    // Neither encoding needs more units than there are bytes in valid UTF-8.
    let first = output.count
    output.reserve(first + #sizeof(Unit) * source.count)
    #[Swag.Trusted("The new bytes have room for this count of units. The conversion writes those that it counts, and the others leave the array before anything reads them")]
    {
        let room  = output.emplaceSlice(#sizeof(Unit) * source.count)
        let units = Swag.makeSlice(cast([*] Unit, room.buffer), source.count)
        output.truncate(first + #sizeof(Unit) * encodeWideUtf8!{Unit, Swapped}(units, source))
    }
}

// Writes validated UTF-8 as units in `target`, which has one for each byte of `source`, and returns the number of units written.
private func encodeWideUtf8!{Unit, Swapped: bool}(target: [..] Unit, source: [..] const u8)->u64
{
    var input   = source
    var written = 0_u64

    const VectorSize   = #sizeof(Math.Simd.U8x16)
    const TripletLanes = cast(Math.Simd.U8x16, [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128])
    while input.count
    {
        if input.count >= VectorSize
        {
            let bytes = Slice.loadAt!{Math.Simd.U8x16}(input)
            let mask  = Math.Simd.bitmask(bytes)
            if not (mask & 1)
            {
                let low  = Math.Simd.widenLow(bytes)
                let high = Math.Simd.widenHigh(bytes)
                #static if Unit == u16
                {
                    Slice.storeAt(target, written, Swapped ? low << 8 : low)
                    Slice.storeAt(target, written + 8, Swapped ? high << 8 : high)
                }
                else
                {
                    let first  = Math.Simd.widenLow(low)
                    let second = Math.Simd.widenHigh(low)
                    let third  = Math.Simd.widenLow(high)
                    let fourth = Math.Simd.widenHigh(high)
                    Slice.storeAt(target, written, Swapped ? first << 24 : first)
                    Slice.storeAt(target, written + 4, Swapped ? second << 24 : second)
                    Slice.storeAt(target, written + 8, Swapped ? third << 24 : third)
                    Slice.storeAt(target, written + 12, Swapped ? fourth << 24 : fourth)
                }

                // There is capacity for the entire block. Only commit the leading ASCII
                // units, so the next iteration overwrites any following lanes.
                if not mask
                {
                    input   = input[VectorSize to]
                    written += VectorSize
                }
                else
                {
                    let ascii = Swag.trailingZeros(mask)
                    input   = input[ascii to]
                    written += ascii
                }

                continue
            }

            // The input is already valid. A matching prefix pattern is enough to decode
            // a homogeneous group without splitting it into individual runes.
            if mask == 0xFFFF
            {
                let first = input[0]
                if first < 0xE0
                {
                    let pairs = cast #bit(Math.Simd.U16x8, bytes)
                    if Math.Simd.allTrue((pairs & Math.Simd.splat(0xC0E0_u16)) == Math.Simd.splat(0x80C0_u16))
                    {
                        let values = ((pairs & Math.Simd.splat(0x1F_u16)) << 6) | ((pairs >> 8) & Math.Simd.splat(0x3F_u16))
                        #static if Unit == u16
                        {
                            Slice.storeAt(target, written, Swapped ? Swag.byteSwap(values) : values)
                        }
                        else
                        {
                            storeFourTextRunes!{Unit, Swapped, false}(target, written, Math.Simd.widenLow(values))
                            storeFourTextRunes!{Unit, Swapped, false}(target, written + 4, Math.Simd.widenHigh(values))
                        }

                        input   = input[VectorSize to]
                        written += 8
                        continue
                    }
                }
                else if first < 0xF0
                {
                    let triples = cast #bit(Math.Simd.U32x4, Math.Simd.shuffle(bytes, TripletLanes))
                    if Math.Simd.allTrue((triples & Math.Simd.splat(0x00C0C0F0_u32)) == Math.Simd.splat(0x008080E0_u32))
                    {
                        let low    = (triples >> 16) & Math.Simd.splat(0x3F_u32)
                        let middle = ((triples >> 8) & Math.Simd.splat(0x3F_u32)) << 6
                        let high   = (triples & Math.Simd.splat(0xF_u32)) << 12
                        storeFourTextRunes!{Unit, Swapped, false}(target, written, low | middle | high)
                        input   = input[12 to]
                        written += 4
                        continue
                    }
                }
                else
                {
                    let groups = cast #bit(Math.Simd.U32x4, bytes)
                    if Math.Simd.allTrue((groups & Math.Simd.splat(0xC0C0C0F8_u32)) == Math.Simd.splat(0x808080F0_u32))
                    {
                        let low    = (groups >> 24) & Math.Simd.splat(0x3F_u32)
                        let middle = (((groups >> 16) & Math.Simd.splat(0x3F_u32)) << 6) |
                                     (((groups >> 8) & Math.Simd.splat(0x3F_u32)) << 12)
                        let high = (groups & Math.Simd.splat(7_u32)) << 18
                        storeFourTextRunes!{Unit, Swapped, true}(target, written, low | middle | high)
                        input   = input[VectorSize to]
                        written += Unit == u16 ? 8 : 4
                        continue
                    }
                }
            }
        }

        let decoded = Utf8.decodeValidRune(input)
        var scalar  = decoded.c
        #static if Unit == u16
        {
            if decoded.eat == 4
            {
                let supplementary = scalar - 0x10000
                let high = cast(u16, 0xD800 + (supplementary >> 10))
                target[written] = Swapped ? Math.byteSwap(high) : high
                written         += 1
                scalar          = 0xDC00 + (supplementary & 0x3FF)
            }
        }

        let value = cast(Unit, scalar)
        target[written] = Swapped ? Math.byteSwap(value) : value
        written         += 1
        input           = input[decoded.eat to]
    }

    return written
}

#[Swag.Inline]
internal func validateEncodeInput(source: [..] const u8) fail
{
    if not Utf8.isValid(source)
    {
        fail InvalidFormatError{"text is not valid UTF-8"}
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
    let source = cast([..] const u8, text)
    try validateEncodeInput(source)

    var result: Array!{u8}
    if includeBom
    {
        result.add(byteOrderMark(encoding))
    }

    if not source.count
    {
        return result
    }

    switch #complete encoding
    {
    case .Utf8:
        result.add(source)

    case .Windows1252:
        return try encodeWindows1252(source)

    case .Utf16Le, .Utf16Be:
        let littleEndian = encoding == .Utf16Le
        #static if BIG_ENDIAN
        {
            for value in Unicode.fromUtf8(source)
            {
                var units: [2] u16
                let count = Utf16.encodeRune(units, value)
                for index in count
                {
                    appendUnit(ref result, units[index], littleEndian)
                }
            }
        }
        else
        {
            if littleEndian
            {
                appendWideUtf8!{u16, false}(ref result, source)
            }
            else
            {
                appendWideUtf8!{u16, true}(ref result, source)
            }
        }

    case .Utf32Le, .Utf32Be:
        let littleEndian = encoding == .Utf32Le
        #static if BIG_ENDIAN
        {
            for value in Unicode.fromUtf8(source)
            {
                appendUnit(ref result, cast(u32, value), littleEndian)
            }
        }
        else
        {
            if littleEndian
            {
                appendWideUtf8!{u32, false}(ref result, source)
            }
            else
            {
                appendWideUtf8!{u32, true}(ref result, source)
            }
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

private func appendWindows1252(result: *String, bytes: [..] const u8)
{
    let first = result.length
    #[Swag.Trusted("The conversion writes the bytes that it counts, and the others leave the string before anything reads them")]
    {
        result.truncate(first + decodeWindows1252(result.emplaceSlice(bytes.count * 3 + 1), bytes))
    }
}

// Writes the runes of `bytes` in `target`, which has three bytes for each of them and one more, since an encoder of runes asks for
// four, and returns the number of bytes written.
private func decodeWindows1252(target: [..] u8, bytes: [..] const u8)->u64
{
    const VectorSize = #sizeof(Math.Simd.U8x16)
    var written = 0_u64
    var offset  = 0_u64
    while offset < bytes.count
    {
        let length = Math.min(VectorSize, bytes.count - offset)
        if length == VectorSize
        {
            let block = Slice.loadAt!{Math.Simd.U8x16}(bytes, offset)
            if not Math.Simd.bitmask(block)
            {
                Slice.storeAt(target, written, block)
                written += length
                offset  += length
                continue
            }

            // Outside the Windows-1252 supplement, every high byte maps to its Latin-1 code point.
            if Math.Simd.allTrue(block >= Math.Simd.splat(0xA0_u8))
            {
                let lead = (block >> 6) | Math.Simd.splat(0xC0_u8)
                let tail = (block & Math.Simd.splat(0x3F_u8)) | Math.Simd.splat(0x80_u8)
                Slice.storeAt(target, written, Math.Simd.interleaveLow(lead, tail))
                Slice.storeAt(target, written + VectorSize, Math.Simd.interleaveHigh(lead, tail))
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
                target[written] = byte
                written         += 1
            }
            else
            {
                written += Utf8.encodeRune(target[written to], windows1252Rune(byte))
            }
        }

        offset += length
    }

    return written
}

// Stops at a byte that could begin a valid UTF-8 scalar.
private func skipInvalidUtf8Blocks(bytes: [..] const u8, start: u64)->u64
{
    const BlockSize = #sizeof(Math.Simd.U8x16)
    var next = start
    while bytes.count - next > BlockSize
    {
        let block = Slice.loadAt!{Math.Simd.U8x16}(bytes, next)
        let ascii = 0xFFFF_u32 ^ Math.Simd.bitmask(block)
        let leads = Math.Simd.bitmask((block >= Math.Simd.splat(0xC2_u8)) &
                                      (block <= Math.Simd.splat(0xF4_u8)))
        let following    = Slice.loadAt!{Math.Simd.U8x16}(bytes, next + 1)
        let continuation = Math.Simd.bitmask((following & Math.Simd.splat(0xC0_u8)) == Math.Simd.splat(0x80_u8))
        let candidates   = ascii | (leads & continuation)
        if candidates
        {
            return next + Swag.trailingZeros(candidates)
        }

        next += BlockSize
    }

    return next
}

// Reuses the already validated prefix and replaces each malformed byte individually.
internal func repairUtf8(bytes: [..] const u8, firstInvalid: u64)->String
{
    const ReplacementCount = 64
    const Replacements     = #run
    {
        var buffer: [ReplacementCount * 3] u8
        for index in ReplacementCount
        {
            buffer[index * 3]     = 0xEF
            buffer[index * 3 + 1] = 0xBF
            buffer[index * 3 + 2] = 0xBD
        }

        return buffer
    }

    var result: #returntype
    let slack = bytes.count >= StringSmallSize ? 2 * Math.min(bytes.count - firstInvalid, ReplacementCount) : 0_u64
    result.reserve(bytes.count + 1 + slack)
    var cursor = 0_u64
    var valid  = firstInvalid
    while cursor < bytes.count
    {
        result.append(cast(string, bytes[cursor to][until valid]))
        cursor += valid
        if cursor == bytes.count
        {
            break
        }

        let invalidStart = cursor
        cursor += 1
        while cursor < bytes.count
        {
            if cursor - invalidStart == 8 and bytes.count - cursor > #sizeof(Math.Simd.U8x16)
            {
                cursor = skipInvalidUtf8Blocks(bytes, cursor)
            }

            let first = bytes[cursor]
            if first < 0x80
            {
                break
            }

            if first >= 0xC2 and
               first <= 0xF4 and
               bytes.count - cursor >= 2 and
               (bytes[cursor + 1] & 0xC0) == 0x80 and
               Utf8.decodeRune(bytes[cursor to]).eat > 1
            {
                break
            }

            cursor += 1
        }

        let count = cursor - invalidStart
        result.grow(result.length + count * 3 + 1)
        for _ in count / ReplacementCount
        {
            result.append(cast(string, Replacements[to]))
        }

        result.append(cast(string, Replacements[until (count % ReplacementCount) * 3]))
        valid = Utf8.validPrefixLength(bytes[cursor to])
    }

    return result
}

// Converts `bytes` to UTF-8, reading them as `encoding` spells characters.
//
// A leading byte-order mark remains part of the text. Malformed sequences and a partial final
// UTF-16 or UTF-32 code unit become replacement characters. Readers of separate file segments can
// use [[Core.File.FileStream.readTextChunk]] to keep each character within one segment.
func decode(bytes: [..] const u8, encoding: Encoding)->String
{
    let complete = bytes.count - bytes.count % unitSize(encoding)
    if complete == bytes.count
    {
        return decodeUnits(bytes, encoding)
    }

    var result = decodeUnits(bytes[until complete], encoding)
    result.append("\uFFFD")
    return result
}

private func decodeUnits(bytes: [..] const u8, encoding: Encoding)->String
{
    if not bytes.count
    {
        return {}
    }

    if encoding == .Utf8
    {
        let prefix = Utf8.validPrefixLength(bytes)
        if prefix == bytes.count
        {
            return String.from(cast(string, bytes))
        }

        return repairUtf8(bytes, prefix)
    }

    var result: String
    appendEncodedUnits(ref result, bytes, encoding)
    return result
}

// Returns the non-UTF-8 prefix that can be decoded before the next chunk arrives.
internal func completeEncodedPrefix(bytes: [..] const u8, encoding: Encoding)->u64
{
    let unit     = unitSize(encoding)
    var complete = bytes.count - bytes.count % unit
    if unit == 2 and complete
    {
        // Keep full UTF-16 vectors together where character boundaries permit.
        const BlockSize = #sizeof(Math.Simd.U16x8)
        if complete >= BlockSize
        {
            complete -= complete % BlockSize
        }

        let highByte = bytes[complete - (encoding == .Utf16Be ? 2 : 1)]
        if highByte >= 0xD8 and highByte <= 0xDB
        {
            return complete - 2
        }
    }

    return complete
}

// Returns the numbers that `bytes` holds in the byte order of the target, without those that are not complete.
#[Swag.Inline]
private func numbersOf!{T}(bytes: [..] const u8)->[..] const T
    where result from bytes
{
    #[Swag.Trusted("The bytes have this count of numbers, which can be at any address, and any bytes make a number")]
    {
        return Swag.makeSlice(cast([*] const T, bytes.buffer), bytes.count / #sizeof(T))
    }
}

// Appends complete non-UTF-8 code units into owned UTF-8 storage.
internal func appendEncodedUnits(result: *String, bytes: [..] const u8, encoding: Encoding)
    where ends result
{
    if not bytes.count
    {
        return
    }

    switch #complete encoding
    {
    case .Utf8:
        Swag.assert(false)

    case .Windows1252:
        appendWindows1252(result, bytes)

    case .Utf16Le, .Utf16Be:
        #static if BIG_ENDIAN
        {
            var units: Array!{u16}
            units.resize(bytes.count / 2)
            let highByte = encoding == .Utf16Be ? 0_u64 : 1_u64
            for i in units.count
            {
                units[i] = Math.make16(bytes[2 * i + highByte], bytes[2 * i + (highByte ^ 1)])
            }

            Utf8.appendUtf16!{false}(result, units.toSlice())
        }
        else
        {
            let units = numbersOf!{u16}(bytes)
            if encoding == .Utf16Be
            {
                Utf8.appendUtf16!{true}(result, units)
            }
            else
            {
                Utf8.appendUtf16!{false}(result, units)
            }
        }

    case .Utf32Le, .Utf32Be:
        #static if BIG_ENDIAN
        {
            var runes: Array!{s32}
            runes.resize(bytes.count / 4)
            let bigEndian = encoding == .Utf32Be
            for i in runes.count
            {
                let code = bigEndian ? Math.readBigEndian!{u32}(bytes, 4 * i) : Math.readLittleEndian!{u32}(bytes, 4 * i)
                runes[i] = cast #bit(s32, code)
            }

            Utf8.appendUnicode!{false}(result, runes.toSlice())
        }
        else
        {
            let runes = numbersOf!{s32}(bytes)
            if encoding == .Utf32Be
            {
                Utf8.appendUnicode!{true}(result, runes)
            }
            else
            {
                Utf8.appendUnicode!{false}(result, runes)
            }
        }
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
func looksLikeText(probe: [..] const u8, encoding: Encoding)->bool
{
    if not probe.count
    {
        return true
    }

    if encoding == .Utf8 and not isValidUtf8Prefix(probe)
    {
        return false
    }

    let text = decodeUnits(probe, encoding)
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
