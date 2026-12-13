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
func hasBom(bytes: [..] const u8, encoding: Encoding)->bool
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
internal func countZeroPositions(bytes: [..] const u8)->{ even: u64, odd: u64 }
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
private func isValidUtf8Prefix(bytes: [..] const u8)->bool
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
    result.reserve(source.count)
    let start  = result.storage()
    var target = start
    var input  = source.buffer
    var left   = source.count

    const VectorSize = #sizeof(Math.Simd.U8x16)
    while left
    {
        if left >= VectorSize
        {
            let block = Math.Simd.load(input)
            let mask  = Math.Simd.bitmask(block)
            if not (mask & 1)
            {
                // The allocation has room for the whole block. The next output overwrites
                // any bytes after its ASCII prefix.
                Math.Simd.store(target, block)
                let ascii = mask ? cast(u64, Swag.trailingZeros(mask)) : VectorSize
                input, target += ascii
                left -= ascii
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
                            Math.Simd.storeLow8(target, Math.Simd.packUnsigned(signed, signed))
                            input  += VectorSize
                            left   -= VectorSize
                            target += 8
                            continue
                        }
                    }
                }
            }
        }

        let {c, eat} = Utf8.decodeValidRune(input)
        if c <= 0x7F or 0xA0 <= c and c <= 0xFF
        {
            deref target = cast(u8, c)
        }
        else
        {
            let byte = Windows1252Reverse[windows1252Slot(c)]
            if not byte or cast(u32, Windows1252Supplement[byte - 0x80]) != c
            {
                fail InvalidFormatError{"text contains a rune that Windows-1252 cannot encode"}
            }

            deref target = byte
        }

        target += 1
        input  += eat
        left   -= eat
    }

    result.count = cast(u64, target - start)
    return result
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

#[Swag.Inline]
private func storeFourTextRunes!{Unit, Swapped: bool, Supplementary: bool}(target: [*] Unit, values: Math.Simd.U32x4)
{
    #static if Unit == u32
    {
        Math.Simd.store(target, Swapped ? Swag.byteSwap(values) : values)
    }
    else if Supplementary
    {
        let payload = values - Math.Simd.splat(0x10000_u32)
        let first   = (payload >> 10) | Math.Simd.splat(0xD800_u32)
        let last    = ((payload & Math.Simd.splat(0x3FF_u32)) | Math.Simd.splat(0xDC00_u32)) << 16
        let words   = cast #bit(Math.Simd.U16x8, first | last)
        Math.Simd.store(target, Swapped ? Swag.byteSwap(words) : words)
    }
    else
    {
        let signed = cast #bit(Math.Simd.S32x4, values)
        let words  = Math.Simd.packUnsigned(signed, signed)
        let native = Swapped ? Swag.byteSwap(words) : words
        Math.Simd.storeLow8(cast([*] u8, target), cast #bit(Math.Simd.U8x16, native))
    }
}

// Appends validated UTF-8 as UTF-16 or UTF-32 on a little-endian host.
private func appendWideUtf8!{Unit, Swapped: bool}(output: *Array!{u8}, source: [..] const u8)
{
    // Neither encoding needs more units than there are bytes in valid UTF-8.
    output.reserve(output.count + #sizeof(Unit) * source.count)
    let start  = cast([*] Unit, unwrap output.buffer + output.count)
    var target = start
    var input  = source.buffer
    var left   = source.count

    const VectorSize   = #sizeof(Math.Simd.U8x16)
    const TripletLanes = cast(Math.Simd.U8x16, [0_u8, 1, 2, 128, 3, 4, 5, 128, 6, 7, 8, 128, 9, 10, 11, 128])
    while left
    {
        if left >= VectorSize
        {
            let bytes = Math.Simd.load(input)
            let mask  = Math.Simd.bitmask(bytes)
            if not (mask & 1)
            {
                let low  = Math.Simd.widenLow(bytes)
                let high = Math.Simd.widenHigh(bytes)
                #static if Unit == u16
                {
                    Math.Simd.store(target, Swapped ? low << 8 : low)
                    Math.Simd.store(target + 8, Swapped ? high << 8 : high)
                }
                else
                {
                    let first  = Math.Simd.widenLow(low)
                    let second = Math.Simd.widenHigh(low)
                    let third  = Math.Simd.widenLow(high)
                    let fourth = Math.Simd.widenHigh(high)
                    Math.Simd.store(target, Swapped ? first << 24 : first)
                    Math.Simd.store(target + 4, Swapped ? second << 24 : second)
                    Math.Simd.store(target + 8, Swapped ? third << 24 : third)
                    Math.Simd.store(target + 12, Swapped ? fourth << 24 : fourth)
                }

                // There is capacity for the entire block. Only commit the leading ASCII
                // units, so the next iteration overwrites any following lanes.
                if not mask
                {
                    input, target += VectorSize
                    left -= VectorSize
                }
                else
                {
                    let ascii = Swag.trailingZeros(mask)
                    input, target += ascii
                    left -= ascii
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
                            Math.Simd.store(target, Swapped ? Swag.byteSwap(values) : values)
                        }
                        else
                        {
                            storeFourTextRunes!{Unit, Swapped, false}(target, Math.Simd.widenLow(values))
                            storeFourTextRunes!{Unit, Swapped, false}(target + 4, Math.Simd.widenHigh(values))
                        }

                        input  += VectorSize
                        left   -= VectorSize
                        target += 8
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
                        storeFourTextRunes!{Unit, Swapped, false}(target, low | middle | high)
                        input  += 12
                        left   -= 12
                        target += 4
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
                        storeFourTextRunes!{Unit, Swapped, true}(target, low | middle | high)
                        input  += VectorSize
                        left   -= VectorSize
                        target += Unit == u16 ? 8 : 4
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
                deref target = Swapped ? Math.byteSwap(high) : high
                target       += 1
                scalar       = 0xDC00 + (supplementary & 0x3FF)
            }
        }

        let value = cast(Unit, scalar)
        deref target = Swapped ? Math.byteSwap(value) : value
        target       += 1
        input        += decoded.eat
        left         -= decoded.eat
    }

    output.count += #sizeof(Unit) * cast(u64, target - start)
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
        switch encoding
        {
        case .Utf8:
            result.add(cast([..] const u8, Utf8Bom))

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
                    append16(ref result, units[index], littleEndian)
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
                append32(ref result, cast(u32, value), littleEndian)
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
    const VectorSize = #sizeof(Math.Simd.U8x16)
    result.grow(result.length + bytes.count * 3 + 1)
    let destination = result.storage() + result.length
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
    result.length        += written
}

// Stops at a byte that could begin a valid UTF-8 scalar.
private func skipInvalidUtf8Blocks(start, end: [*] const u8)->[*] const u8
{
    const BlockSize = #sizeof(Math.Simd.U8x16)
    var next = start
    while end - next > BlockSize
    {
        let block = Math.Simd.load(next)
        let ascii = 0xFFFF_u32 ^ Math.Simd.bitmask(block)
        let leads = Math.Simd.bitmask((block >= Math.Simd.splat(0xC2_u8)) &
                                      (block <= Math.Simd.splat(0xF4_u8)))
        let following    = Math.Simd.load(next + 1)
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
    let end    = bytes.buffer + bytes.count
    var cursor = bytes.buffer
    var valid  = firstInvalid
    while cursor < end
    {
        result.append(Swag.makeString(cursor, valid))
        cursor += valid
        if cursor == end
        {
            break
        }

        let invalidStart = cursor
        cursor += 1
        while cursor < end
        {
            if cursor - invalidStart == 8 and end - cursor > #sizeof(Math.Simd.U8x16)
            {
                cursor = skipInvalidUtf8Blocks(cursor, end)
            }

            let first = deref cursor
            if first < 0x80
            {
                break
            }

            if first >= 0xC2 and
               first <= 0xF4 and
               end - cursor >= 2 and
               (cursor[1] & 0xC0) == 0x80 and
               Utf8.decodeRune(Swag.makeSlice(cursor, cast(u64, end - cursor))).eat > 1
            {
                break
            }

            cursor += 1
        }

        let count = cast(u64, cursor - invalidStart)
        if count <= ReplacementCount
        {
            result.append(Swag.makeString(ref Replacements[0], count * 3))
        }
        else
        {
            let newLength = result.length + count * 3
            result.grow(newLength + 1)
            let target = result.storage()
            var output = target + result.length
            for count / ReplacementCount
            {
                Memory.copy(output, ref Replacements[0], #sizeof(Replacements))
                output += #sizeof(Replacements)
            }

            Memory.copy(output, ref Replacements[0], (count % ReplacementCount) * 3)
            result.length     = newLength
            target[newLength] = 0
        }

        valid = Utf8.validPrefixLength(Swag.makeSlice(cursor, cast(u64, end - cursor)))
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

// Appends complete non-UTF-8 code units into owned UTF-8 storage.
internal func appendEncodedUnits(result: *String, bytes: [..] const u8, encoding: Encoding)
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
            let units = Swag.makeSlice(cast([*] const u16, bytes.buffer), bytes.count / 2)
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
            var runes: Array!{rune}
            runes.resize(bytes.count / 4)
            let bigEndian = encoding == .Utf32Be
            for i in runes.count
            {
                let unit = bytes.buffer + 4 * i
                let code = bigEndian ? Math.make32(unit[0], unit[1], unit[2], unit[3]) :
                           Math.make32(unit[3], unit[2], unit[1], unit[0])
                runes[i] = cast #bit(rune, code)
            }

            Utf8.appendUnicode!{false}(result, runes.toSlice())
        }

        else
        {
            let runes = Swag.makeSlice(cast([*] const rune, bytes.buffer), bytes.count / 4)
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
