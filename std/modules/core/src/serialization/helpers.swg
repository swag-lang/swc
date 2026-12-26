#global namespace Serialization

using Core.Errors, Core.Math

#[Swag.Inline]
internal func jsonEscapeMask(block: Simd.U8x16)->u32
{
    return Simd.bitmask((block < Simd.splat(0x20_u8)) |
                        (block == Simd.splat('"'_u8)) |
                        (block == Simd.splat('\\'_u8)))
}

#[Swag.Inline]
internal func jsonEscapeMask(block: #simd [32] u8)->u32
{
    var zero: #simd [32] u8
    return Swag.vecMask((block < (zero | 0x20_u8)) |
                        (block == (zero | '"'_u8)) |
                        (block == (zero | '\\'_u8)))
}

#[Swag.Inline]
internal func jsonNeedsEscape(byte: u8)->bool => byte < 0x20 or byte == '"' or byte == '\\'

// Returns the run of JSON string bytes that can be copied verbatim.
internal func jsonPlainByteCount(bytes: [..] const u8)->u64
{
    if bytes.count and jsonNeedsEscape(bytes[0])
    {
        return 0
    }

    alias WideBlock = #simd [32] u8
    const WideSize = #sizeof(WideBlock)
    const TailSize = #sizeof(Simd.U8x16)
    var length = 0_u64
    if bytes.count >= TailSize
    {
        // Most property names and escaped spans end in the first few bytes.
        let special = jsonEscapeMask(Simd.load(bytes.buffer))
        if special
        {
            return Math.trailingZeros(special)
        }

        length = TailSize
    }

    while bytes.count - length >= WideSize
    {
        let block   = cast([*] const WideBlock, bytes.buffer + length)[0]
        let special = jsonEscapeMask(block)
        if special
        {
            return length + Math.trailingZeros(special)
        }

        length += WideSize
    }

    if bytes.count - length >= TailSize
    {
        let special = jsonEscapeMask(Simd.load(bytes.buffer + length))
        if special
        {
            return length + Math.trailingZeros(special)
        }

        length += TailSize
    }

    while length < bytes.count
    {
        if jsonNeedsEscape(bytes[length])
        {
            break
        }

        length += 1
    }

    return length
}

// Non-ASCII XML 1.0 NameStartChar (Fifth Edition).
private func isXmlNameStartChar(c: rune)->bool
{
    return (0xC0 <= c and c <= 0xD6) or
           (0xD8 <= c and c <= 0xF6) or
           (0xF8 <= c and c <= 0x2FF) or
           (0x370 <= c and c <= 0x37D) or
           (0x37F <= c and c <= 0x1FFF) or
           (0x200C <= c and c <= 0x200D) or
           (0x2070 <= c and c <= 0x218F) or
           (0x2C00 <= c and c <= 0x2FEF) or
           (0x3001 <= c and c <= 0xD7FF) or
           (0xF900 <= c and c <= 0xFDCF) or
           (0xFDF0 <= c and c <= 0xFFFD) or
           (0x10000 <= c and c <= 0xEFFFF)
}

// Non-ASCII XML 1.0 NameChar (Fifth Edition).
private func isXmlNameChar(c: rune)->bool
{
    return isXmlNameStartChar(c) or
           c == 0xB7 or
           (0x300 <= c and c <= 0x36F) or
           (0x203F <= c and c <= 0x2040)
}

internal func xmlIsName(value: string)->bool
{
    if value.count == 0
    {
        return false
    }

    var offset = 0_u64
    while offset < value.count
    {
        let byte = value[offset]
        if byte < 0x80
        {
            let lower   = byte | 0x20
            let initial = lower >= 'a' and lower <= 'z' or byte == '_' or byte == ':'
            if not initial and (not offset or (byte != '-' and byte != '.' and not Latin1.isDigit(byte)))
            {
                return false
            }

            offset += 1
            continue
        }

        let {c, eat} = Utf8.decodeRune(value[offset to])
        if eat < 2 or (offset == 0 ? not isXmlNameStartChar(c) : not isXmlNameChar(c))
        {
            return false
        }

        offset += eat
    }

    return true
}

// Checks an XML character boundary in bytes already known to be well-formed UTF-8.
private func xmlForbiddenAt(bytes: [..] const u8, offset: u64)->bool
{
    let byte = bytes[offset]
    if byte < 0x20
    {
        return byte != '\t' and byte != '\n' and byte != '\r'
    }

    return byte == 0xEF and
           bytes.count - offset >= 3 and
           bytes[offset + 1] == 0xBF and
           bytes[offset + 2] >= 0xBE
}

// Returns the first raw XML 1.0 forbidden character, or the end of validated UTF-8.
internal func xmlForbiddenByteOffset(bytes: [..] const u8)->u64
{
    const VectorSize = #sizeof(Simd.U8x16)
    var offset = 0_u64
    while bytes.count - offset >= VectorSize
    {
        let block      = Simd.load(bytes.buffer + offset)
        let whitespace = (block == Simd.splat('\t'_u8)) |
                         (block == Simd.splat('\n'_u8)) |
                         (block == Simd.splat('\r'_u8))
        let controls   = (block < Simd.splat(0x20_u8)) & ~whitespace
        var candidates = Simd.bitmask(controls | (block == Simd.splat(0xEF_u8)))
        while candidates
        {
            let index = offset + Math.trailingZeros(candidates)
            if xmlForbiddenAt(bytes, index)
            {
                return index
            }

            candidates &= candidates - 1
        }

        offset += VectorSize
    }

    while offset < bytes.count and not xmlForbiddenAt(bytes, offset)
    {
        offset += 1
    }

    return offset
}

internal func appendDecimal(output: *ConcatBuffer, value: u64, negative = false)
    where ends output.firstBucket
{
    var buffer: [20] u8
    let end   = cast([*] u8, ref buffer[0]) + buffer.count
    let start = StrConv.writeAsciiDecimal(end, value, negative)
    output.addBytes(Swag.makeSlice(start, cast(u64, end - start)))
}

internal func appendDecimal(output: *ConcatBuffer, value: s64)
    where ends output.firstBucket
{
    appendDecimal(output, Math.magnitude(value), value < 0)
}

private func writeDecimalValue!{T}(end: [*] u8, value: T)->[*] u8
{
    #static if T == s8 or T == s16 or T == s32 or T == s64
    {
        let signed = cast(s64, value)
        return StrConv.writeAsciiDecimal(end, Math.magnitude(signed), signed < 0)
    }
    else
    {
        return StrConv.writeAsciiDecimal(end, cast(u64, value), false)
    }
}

// Appends integers or Booleans separated by a byte or a bounded byte sequence.
internal func appendPrimitiveSequence!{T, Delimiter}(output: *ConcatBuffer, data: [*] const T, count: u64, delimiter: Delimiter)
    where ends output.firstBucket
{
    var block: [1024] u8
    const MaxValueSize = T == bool ? 5 : 20
    var digits: [20] u8
    let end           = cast([*] u8, ref digits[0]) + digits.count
    var length        = 0_u64
    var delimiterSize = 1_u64
    #static if Delimiter != u8
    {
        delimiterSize = delimiter.count
        Swag.assert(delimiterSize <= block.count - MaxValueSize)
    }

    for index in count
    {
        if block.count - length < MaxValueSize + delimiterSize
        {
            output.addBytes(block[until length], contiguous: false)
            length = 0
        }

        if index
        {
            #static if Delimiter == u8
            {
                block[length] = delimiter
            }
            else
            {
                Memory.copy(ref block[length], delimiter.buffer, delimiterSize)
            }

            length += delimiterSize
        }

        #static if T == bool
        {
            let text = data[index] ? "true" : "false"
            Memory.copy(ref block[length], text.buffer, text.count)
            length += text.count
        }
        else
        {
            let start = writeDecimalValue(end, data[index])
            let size  = cast(u64, end - start)
            Memory.copy(ref block[length], start, size)
            length += size
        }
    }

    if length
    {
        output.addBytes(block[until length], contiguous: false)
    }
}

#[Swag.Inline]
internal func isAsciiBlank(value: u8)->bool => value == ' ' or value == '\t' or value == '\n' or value == '\r'

private func skipLongAsciiBlanks(start, end: [*] const u8)->[*] const u8
{
    const VectorSize = #sizeof(Simd.U8x16)
    let spaces   = Simd.splat(' '_u8)
    let tabs     = Simd.splat('\t'_u8)
    let newlines = Simd.splat('\n'_u8)
    let returns  = Simd.splat('\r'_u8)

    var blankCursor: [*] const u8 = start
    while end - blankCursor >= VectorSize
    {
        let block = Simd.load(blankCursor)
        let mask  = Simd.bitmask((block == spaces) | (block == tabs) | (block == newlines) | (block == returns))
        if mask != 0xFFFF
        {
            return blankCursor + Math.trailingZeros(~mask)
        }

        blankCursor += VectorSize
    }

    while blankCursor < end and isAsciiBlank(deref blankCursor)
    {
        blankCursor += 1
    }

    return blankCursor
}

#[Swag.Inline]
internal func skipAsciiBlanks(start, end: [*] const u8)->[*] const u8
    where result from start
{
    var blankEnd = start
    while blankEnd < end and isAsciiBlank(deref blankEnd)
    {
        blankEnd += 1
        if blankEnd - start == 8 and end - blankEnd >= 16
        {
            let longBlankStart = assume cast([*] const u8, blankEnd)
            return skipLongAsciiBlanks(longBlankStart, end)
        }
    }

    return assume cast([*] const u8, blankEnd)
}

internal struct DecimalFloatSpan
{
    end:   maybe [*] const u8
    value: f64
}

// Parses a bounded, canonical decimal with up to 19 significand digits and three exponent digits.
internal func scanDecimalFloat(start, end: [*] const u8)->DecimalFloatSpan
    where result from start
{
    const MaxDigits = 19
    const PowersOfTen: [16] f64 = [1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7,
                                   1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15]
    var cursor   = start
    let negative = cursor < end and deref cursor == '-'
    if negative
    {
        cursor += 1
    }

    if cursor == end or not Latin1.isDigit(deref cursor)
    {
        return {}
    }

    let integerStart = cursor
    var mantissa     = cast(u64, deref cursor - '0'_u8)
    cursor += 1
    if not mantissa and cursor < end and Latin1.isDigit(deref cursor)
    {
        return {}
    }

    while cursor < end and Latin1.isDigit(deref cursor)
    {
        if cursor - integerStart == MaxDigits
        {
            return {}
        }

        mantissa = mantissa * 10 + cast(u64, deref cursor - '0'_u8)
        cursor   += 1
    }

    var fraction = 0_u64
    if cursor < end and deref cursor == '.'
    {
        cursor += 1
        let fractionStart = cursor
        while cursor < end and Latin1.isDigit(deref cursor)
        {
            if cursor - integerStart == MaxDigits + 1
            {
                return {}
            }

            mantissa = mantissa * 10 + cast(u64, deref cursor - '0'_u8)
            cursor   += 1
        }

        fraction = cast(u64, cursor - fractionStart)
        if not fraction
        {
            return {}
        }
    }

    var exponent    = -cast(s64, fraction)
    let hasExponent = cursor < end and (deref cursor == 'e' or deref cursor == 'E')
    if hasExponent
    {
        cursor += 1
        let negativeExponent = cursor < end and deref cursor == '-'
        if negativeExponent or (cursor < end and deref cursor == '+')
        {
            cursor += 1
        }

        let exponentStart = cursor
        var power         = 0_s64
        while cursor < end and Latin1.isDigit(deref cursor)
        {
            if cursor - exponentStart == 3
            {
                return {}
            }

            power  = power * 10 + cast(s64, deref cursor - '0'_u8)
            cursor += 1
        }

        if cursor == exponentStart
        {
            return {}
        }

        exponent += negativeExponent ? -power : power
    }
    else if cursor - integerStart <= (fraction ? 16 : 15)
    {
        let value = fraction ? cast(f64, mantissa) / PowersOfTen[fraction] : cast(f64, mantissa)
        return {end: cursor, value: negative ? -value : value}
    }

    let exact = StrConv.Atod.exact(negative, mantissa, exponent)
    if exact.ok
    {
        return {end: cursor, value: exact.f}
    }

    let scaled = StrConv.Atod.eiselLemire64(negative, mantissa, exponent)
    return scaled.ok ? {end: cursor, value: scaled.f} : {}
}

// Moves `values` into `destination`, reusing the storage of the destination when it is large enough.
internal func replaceArray!{T}(destination, values: *Array!{T})
    where destination keeps values
    where ends destination
    where ends values
{
    if values.count <= destination.capacity
    {
        destination.clear()
        destination.add(values.toSlice())
    }
    else
    {
        destination.free()
        deref destination = #nodrop #move deref values
    }
}

internal struct DecimalIntegerSpan
{
    end:      maybe [*] const u8
    value:    u64
    negative: bool
}

internal struct DecimalDigitPrefix
{
    value:  u64
    digits: u64
}

// In a little-endian word, the first flagged high bit marks the first non-digit byte.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
internal func decimalNonDigitMask(word: u64)->u64
{
    // Carries can propagate only beyond the first non-digit.
    return ((word + 0x4646_4646_4646_4646_u64) | (word - 0x3030_3030_3030_3030_u64)) & 0x8080_8080_8080_8080_u64
}

// Reads up to eight digits after the caller has checked the first byte and the load bound.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func readDecimalPrefix8(source: [*] const u8)->DecimalDigitPrefix
{
    var word: u64
    Memory.copy(ref word, source, #sizeof(u64))
    const Zeros = 0x3030_3030_3030_3030_u64
    let nonDigits = decimalNonDigitMask(word)
    let digits    = Swag.trailingZeros(nonDigits) / 8
    var packed    = (word - Zeros) << ((8 - digits) * 8)
    packed = (packed * 10 + (packed >> 8)) & 0x00FF_00FF_00FF_00FF_u64
    packed = (packed * 100 + (packed >> 16)) & 0x0000_FFFF_0000_FFFF_u64
    return {value: (packed * 10_000 + (packed >> 32)) & 0xFFFF_FFFF_u64, digits}
}

// Scans a bounded decimal integer with an optional minus and no leading zeros.
#[Swag.Inline]
internal func scanDecimalInteger(start, end: [*] const u8, positiveMax, negativeMax: u64, jsonSyntax: bool)->DecimalIntegerSpan
    where result from start
{
    var decimalEnd = start
    let hasMinus   = decimalEnd < end and deref decimalEnd == '-'
    if hasMinus
    {
        if not negativeMax
        {
            return {}
        }

        decimalEnd += 1
    }

    if decimalEnd == end or not Latin1.isDigit(deref decimalEnd)
    {
        return {}
    }

    let firstDigit = deref decimalEnd
    var magnitude  = cast(u64, firstDigit - '0'_u8)
    decimalEnd += 1
    if firstDigit != '0'
    {
        let maximum = hasMinus ? negativeMax : positiveMax
        #static if not BIG_ENDIAN
        {
            let first = decimalEnd - 1
            if end - first >= 8 and
               Latin1.isDigit(first[1]) and
               Latin1.isDigit(first[2]) and
               Latin1.isDigit(first[3])
            {
                let packed = readDecimalPrefix8(assume cast([*] const u8, first))
                if packed.value > maximum
                {
                    return {}
                }

                magnitude  = packed.value
                decimalEnd += packed.digits - 1
                if packed.digits == 8 and end - decimalEnd >= 8 and Latin1.isDigit(deref decimalEnd)
                {
                    let following = readDecimalPrefix8(assume cast([*] const u8, decimalEnd))
                    if following.digits == 8 and maximum >= 100_000_000
                    {
                        if magnitude > maximum / 100_000_000
                        {
                            return {}
                        }

                        let high = magnitude * 100_000_000
                        if following.value > maximum - high
                        {
                            return {}
                        }

                        magnitude  = high + following.value
                        decimalEnd += 8
                    }
                }
            }
        }

        let quotient = maximum / 10
        let residual = maximum - quotient * 10
        while decimalEnd < end and Latin1.isDigit(deref decimalEnd)
        {
            let digit = cast(u64, deref decimalEnd - '0'_u8)
            if magnitude > quotient or (magnitude == quotient and digit > residual)
            {
                return {}
            }

            magnitude  = magnitude * 10 + digit
            decimalEnd += 1
        }
    }
    else if decimalEnd < end and Latin1.isDigit(deref decimalEnd)
    {
        return {}
    }

    if jsonSyntax and
       decimalEnd < end and
       (deref decimalEnd == '.' or deref decimalEnd == 'e' or deref decimalEnd == 'E')
    {
        return {}
    }

    return {end: decimalEnd, value: magnitude, negative: hasMinus}
}

#[Swag.Inline]
internal func signedDecimalValue(magnitude: u64, negative: bool)->s64
{
    return negative and magnitude ? -cast(s64, magnitude - 1) - 1 : cast(s64, magnitude)
}

internal struct TypedInteger!{NT}
{
    end:   maybe [*] const u8     // Null when no integer that fits `NT` starts there.
    value: NT
}

// Scans a decimal integer that fits `NT`, under the rules of [[scanDecimalInteger]].
#[Swag.Inline]
internal func scanTypedInteger!{NT}(start, end: [*] const u8, jsonSyntax: bool)->TypedInteger!{NT}
    where result from start
{
    const Signed      = NT == s8 or NT == s16 or NT == s32 or NT == s64
    const Bits        = #sizeof(NT) * 8
    const PositiveMax = Swag.U64.Max >> (64 - Bits + (Signed ? 1 : 0))
    const NegativeMax = Signed ? 1_u64 << (Bits - 1) : 0_u64
    let span = scanDecimalInteger(start, end, PositiveMax, NegativeMax, jsonSyntax)
    #static if Signed
    {
        return {span.end, cast(NT, signedDecimalValue(span.value, span.negative))}
    }
    else
    {
        return {span.end, cast(NT, span.value)}
    }
}

// Describes a syntax error at byte `seek` of `data`, with its line and column.
internal func textSyntaxError(message: string, data: [*] const u8, seek: u64)->SyntaxError
    where result from nothing
{
    var line, column = 1_u64
    for index in seek
    {
        if data[index] == '\n'
        {
            line   += 1
            column = 1
        }
        else
        {
            column += 1
        }
    }

    var result: #returntype
    result.message = Errors.mkString(message)
    result.seek    = seek
    result.line    = line
    result.col     = column
    return result
}

// Returns the number of bytes `value` takes as a varint.
#[Swag.Inline]
internal func varintWidth(value: u64)->u64
{
    var width     = 1_u64
    var remaining = value >> 7
    while remaining
    {
        width     += 1
        remaining >>= 7
    }

    return width
}

// Writes `value` as a varint, an unsigned LEB128 integer, and returns the number of bytes written.
#[Swag.Inline]
internal func putVarint(destination: [*] u8, value: u64)->u64
{
    var current = value
    var width: u64
    while current >= 0x80
    {
        destination[width] = cast(u8, (current & 0x7F) | 0x80)
        width   += 1
        current >>= 7
    }

    destination[width] = cast(u8, current)
    return width + 1
}

// Writes `value` at the start of `destination` as a varint, an unsigned LEB128 integer, and returns the number of bytes written.
#[Swag.Inline]
internal func putVarint(destination: [..] u8, value: u64)->u64
{
    var current = value
    var width: u64
    while current >= 0x80
    {
        destination[width] = cast(u8, (current & 0x7F) | 0x80)
        width   += 1
        current >>= 7
    }

    destination[width] = cast(u8, current)
    return width + 1
}

// Returns whether a field, or its type, opts out of serialization.
#[Swag.NoDoc]
public func isExcludedField(field: *const Swag.TypeField)->bool
{
    return Reflection.hasAttribute(field, NoSerialize) or
           Reflection.hasAttribute(field.pointedType(), NoSerialize)
}

// Returns the canonical wire key of a field. Explicit keys survive source renames;
// unannotated fields retain the source name as their wire key.
internal func wireFieldKey(val: Swag.TypeValue)->string
{
    return wireFieldKey(val.name, val.attributes)
}

internal func wireFieldKey(field: *const Swag.TypeField)->string
{
    return wireFieldKey(field.name(), field.attributes())
}

private func wireFieldKey(name: maybe string, attributes: maybe [..] const Swag.Attribute)->string
{
    // Inspect the field's own attribute slice. Going through the overload that also
    // accepts `typeinfo` can select the enclosing struct and leak a type-level
    // attribute onto every field.
    let attribute = Reflection.attributeFromSlice(attributes, Serialization.Key)
    let key       = Reflection.attributeValue(attribute, "name")
    if key != null
    {
        return assume cast(string, key)
    }

    return name orelse ""
}

// Returns the explicit stable key of a struct type.
internal func wireTypeKey(type: maybe typeinfo)->string
{
    if not type
    {
        return ""
    }

    let key = Reflection.attributeValue(type, Serialization.TypeKey, "name")
    if key == null
    {
        return ""
    }

    return assume cast (string, key)
}
