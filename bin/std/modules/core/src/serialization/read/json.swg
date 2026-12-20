#global namespace Serialization
#global namespace Read

using Swag, Core.Errors

// Objects up to this many properties are searched linearly; larger ones through a hash table.
const JsonLinearPropertyLimit = 16_u64

// Plain strings at least this long, without their quotes, are indexed once validated.
const JsonMinIndexedStringLength = 256_u64

// One property of a scanned object.
internal struct JsonProperty
{
    name:     string = ""     // Borrows the input, or the reader's storage of escaped names.
    position: u64             // First byte of the value, never zero.
}

// An open object. Its properties are contiguous in the reader's property list.
internal struct JsonObject
{
    firstProperty: u64
    propertyCount: u64
    endPosition:   u64
    fieldBase:     u64     // Its plan fields in the reader's field positions.
    index:         HashTable!{string, u64}     // Name to value position, above the linear limit only.
}

internal struct JsonValueRange
{
    start:         u64
    end:           u64
    booleanCount:  u64     // Nonzero only for arrays of Boolean literals.
    firstProperty: u64     // Objects only: their properties in the reader's property list.
    propertyCount: u64
}

private struct JsonNumberSpan
{
    count:   u64
    problem: maybe string
}

// Property names mostly differ in length or first byte, which are cheaper to test than a full
// comparison.
#[Swag.Inline]
private func jsonSameName(name, other: string)->bool
{
    return name.count == other.count and (not name.count or name[0] == other[0]) and name == other
}

#[Swag.Inline]
private func jsonAsciiEscape(code: u8)->u8
{
    switch code
    {
    case '"', '\\', '/': return code
    case 'b': return '\b'
    case 'f': return '\f'
    case 'n': return '\n'
    case 'r': return '\r'
    case 't': return '\t'
    default:  return 0
    }
}

// Returns four ASCII hexadecimal digits, or a value above 0xFFFF if a lane is invalid.
#[Swag.Inline]
private func jsonHexQuad(source: [*] const u8)->u32
{
    const High = 0x8080_8080_u32
    var word: u32
    Memory.copy(ref word, source, #sizeof(word))
    word = Math.nativeToLittleEndian(word)
    if word & High
    {
        return Swag.U32.Max
    }

    // Setting each lane's high bit prevents a borrow from crossing to another lane.
    let lower   = word | 0x2020_2020_u32
    let digits  = ((word | High) - 0x3030_3030_u32) & (0xB9B9_B9B9_u32 - word)
    let letters = ((lower | High) - 0x6161_6161_u32) & (0xE6E6_E6E6_u32 - lower) & High
    if ((digits | letters) & High) != High
    {
        return Swag.U32.Max
    }

    // 'a' - '0' is 39 above the nibble 10. Only the letter lanes need adjusting.
    let nibbles = lower - 0x3030_3030_u32 - (letters >> 7) * 39
    return ((nibbles & 0xF) << 12) | (nibbles & 0xF00) | ((nibbles >> 12) & 0xF0) | (nibbles >> 24)
}

// Returns zero when the pair is malformed; the scalar reader reports the exact error.
#[Swag.Inline]
private func jsonSurrogatePair(upper: u32, source: [*] const u8, count: u64)->rune
{
    if upper < 0xD800 or upper >= 0xDC00 or count < 10 or source[4] != '\\' or source[5] != 'u'
    {
        return 0
    }

    let lower = jsonHexQuad(source + 6)
    if lower < 0xDC00 or lower > 0xDFFF
    {
        return 0
    }

    return cast(rune, 0x10000 + ((upper - 0xD800) << 10) + lower - 0xDC00)
}

#[Swag.Inline]
private func skipJsonDigits(bytes: [..] const u8, start: u64)->u64
{
    let end    = bytes.buffer + bytes.count
    var cursor = bytes.buffer + start

    #static if not BIG_ENDIAN
    {
        while end - cursor >= #sizeof(u64)
        {
            var word: u64
            Memory.copy(ref word, cursor, #sizeof(u64))
            let nonDigits = decimalNonDigitMask(word)
            if nonDigits
            {
                return cast(u64, cursor - bytes.buffer) + Swag.trailingZeros(nonDigits) / 8
            }

            cursor += #sizeof(u64)
        }
    }

    while cursor < end and Latin1.isDigit(deref cursor)
    {
        cursor += 1
    }

    return cast(u64, cursor - bytes.buffer)
}

private func scanJsonNumber(bytes: [..] const u8)->JsonNumberSpan
{
    var next = 0_u64
    if bytes.count and bytes[0] == '-'
    {
        next += 1
    }

    if next == bytes.count or not Latin1.isDigit(bytes[next])
    {
        return {count: next, problem: "JSON number is missing its integer part"}
    }

    if bytes[next] == '0'
    {
        next += 1
        if next < bytes.count and Latin1.isDigit(bytes[next])
        {
            return {count: next, problem: "JSON number has a leading zero"}
        }
    }
    else
    {
        next = skipJsonDigits(bytes, next + 1)
    }

    if next < bytes.count and bytes[next] == '.'
    {
        let start = next + 1
        next = skipJsonDigits(bytes, start)
        if next == start
        {
            return {count: next, problem: "JSON number is missing digits after its decimal point"}
        }
    }

    if next < bytes.count and (bytes[next] == 'e' or bytes[next] == 'E')
    {
        next += 1
        if next < bytes.count and (bytes[next] == '+' or bytes[next] == '-')
        {
            next += 1
        }

        let start = next
        next = skipJsonDigits(bytes, start)
        if next == start
        {
            return {count: next, problem: "JSON number is missing exponent digits"}
        }
    }

    return {count: next}
}

#[Swag.Inline]
private func scanJsonInteger(start, end: [*] const u8, positiveMax, negativeMax: u64)->DecimalIntegerSpan
    => scanDecimalInteger(start, end, positiveMax, negativeMax, true)

// Returns the width of a valid number, Boolean, null or short string without escapes at `start`,
// or zero for any other value, which the ordinary readers then handle. A string long enough to
// be indexed by the reader is left to them as well.
private func jsonScalarWidth(start, end: [*] const u8)->u64
{
    if start == end
    {
        return 0
    }

    let first = deref start
    if first == '"'
    {
        let available = Math.min(cast(u64, end - start) - 1, JsonMinIndexedStringLength)
        let plain     = jsonPlainByteCount(Swag.makeSlice(start + 1, available))
        return plain < available and start[plain + 1] == '"' ? plain + 2 : 0
    }

    if first == 't' or first == 'f' or first == 'n'
    {
        return StrConv.booleanLiteralWidth(start, end, includeNull: true)
    }

    if first == '-' or Latin1.isDigit(first)
    {
        let span = scanJsonNumber(Swag.makeSlice(start, cast(u64, end - start)))
        return span.problem ? 0 : span.count
    }

    return 0
}

// Consumes a leading run of valid Boolean values and their commas. A nonzero count means
// the entire array was Boolean; otherwise the ordinary scanner resumes at the next value.
private func scanBooleanPrefix(start, end: [*] const u8)->{next: [*] const u8, count: u64}
{
    var next  = start
    var count = 0_u64
    while true
    {
        let width = StrConv.booleanLiteralWidth(next, end)
        if not width
        {
            break
        }

        let afterValue = skipAsciiBlanks(next + width, end)
        if afterValue == end
        {
            break
        }

        if deref afterValue == ']'
        {
            return {next: afterValue, count: count + 1}
        }

        if deref afterValue != ','
        {
            break
        }

        let afterComma = skipAsciiBlanks(afterValue + 1, end)
        if afterComma < end and deref afterComma == ']'
        {
            break
        }

        count += 1
        next  = afterComma
    }

    return {next: next, count: 0_u64}
}

// Reads declaration-driven JSON objects independently of property order.
//
// Missing fields retain their initialized value and unknown properties are ignored.
// Duplicate properties, malformed numbers, trailing commas, and trailing root data fail.
// Strings support every JSON escape, including UTF-16 surrogate pairs in `\uXXXX` escapes.
// The input must be valid UTF-8; invalid byte sequences fail with a SyntaxError.
public struct Json
{
    internal
    {
        stream:            ByteStream                            // Input cursor.
        input:             maybe [..] const u8                   // The bytes of the stream, read directly.
        containerRanges:   Array!{JsonValueRange}                // Validated containers of the outermost object.
        stringRanges:      Array!{JsonValueRange}                // Validated long strings without escapes.
        properties:        Array!{JsonProperty}                  // Scanned properties, contiguous per object.
        pendingProperties: Array!{JsonProperty}                  // Properties of the objects being scanned.
        scanIndexes:       Array!{HashTable!{string, u64}}       // Per scan depth, names of a large object.
        escapedKeys:       ConcatBuffer = {granularity: 256}     // Decoded names of escaped property keys.
        keyScratch:        String                                // Decodes one escaped property key.
        containerHint:     u64                                   // Where the next range lookup starts.
        fieldPositions:    Array!{u64}                           // Per open struct, where each field's value is.
        objects:           Array!{JsonObject}                    // Active object indexes, outermost first.
        containerKinds:    [64] u8                               // Zero for arrays and one for objects.
        firstValues:       [64] bool                             // Whether an active array has read no value yet.
        containerDepth:    u64                                   // Number of active array and object scopes.
    }
}

public impl Json
{
    // Returns zero because JSON has no stream-level schema version.
    mtd version()->u32 => 0

    // Returns true because JSON is textual.
    mtd isTextual()->bool => true

    // Checks that every property of the current object is named in `names`.
    //
    // Matches decoded names case-sensitively without moving the read position. An empty object
    // returns true. Returns false outside an open object, including while reading an array.
    mtd const objectHasOnlyProperties(names: [..] const string)->bool
    {
        if not .containerDepth or .containerKinds[.containerDepth - 1] != 1
        {
            return false
        }

        for property in .objectProperties(.objects.backPtr()) where not Slice.contains(names, property.name)
        {
            return false
        }

        return true
    }

    // Returns the exact source spelling of a property of the current object.
    //
    // The returned range borrows the input supplied to this reader, including any string quotes
    // or container delimiters. A missing property or a scope other than an object returns null.
    // The current read position is preserved.
    mtd objectPropertySource(name: string)->maybe string fail
    {
        if not .containerDepth or .containerKinds[.containerDepth - 1] != 1
        {
            return null
        }

        let start = .findProperty(.objects.backPtr(), name)
        if not start
        {
            return null
        }

        let position = .stream.position()
        defer .stream.setPosition(position)
        .stream.setPosition(start)
        try .skipValue(cast(u32, .containerDepth))
        return cast(string, .stream.data()[start until .stream.position()])
    }

    internal mtd const objectProperties(object: *const JsonObject)->[..] const JsonProperty
        => Swag.makeSlice(.properties.storage() + object.firstProperty, object.propertyCount)

    // Returns the position of the value of property `name`, or zero when the object has none.
    internal mtd findProperty(object: *JsonObject, name: string)->u64
    {
        if object.propertyCount > JsonLinearPropertyLimit
        {
            let entry = object.index.tryFind(name)
            return entry ? entry.value : 0
        }

        for property in .objectProperties(object) where jsonSameName(property.name, name)
        {
            return property.position
        }

        return 0
    }

    internal mtd getError(message: string)->SyntaxError
    {
        var result: #returntype
        result.message = Errors.mkString(message)
        result.seek    = .stream.position()
        result.line    = 1
        result.col     = 1

        let data = .stream.data()
        for i in result.seek
        {
            if data[i] == '\n'
            {
                result.line += 1
                result.col  = 1
            }
            else
            {
                result.col += 1
            }
        }

        return result
    }

    #[Swag.Inline]
    internal mtd expectByte(expected: u8, message: string) fail
    {
        if .readByte() != expected
        {
            fail .getError(message)
        }
    }

    // The cursor helpers below are the stream's own, specialized for reading on hot paths.
    #[Swag.Inline]
    internal mtd remainingBytes()->[..] const u8
    {
        let start = .input.buffer orelse cast([*] const u8, cast(u64, 1))
        return Swag.makeSlice(start + .stream.seek, .input.count - .stream.seek)
    }

    #[Swag.Inline]
    internal mtd peekByte()->u8
    {
        let position = .stream.seek
        let bytes    = .input.buffer
        return bytes and position < .input.count ? bytes[position] : 0
    }

    #[Swag.Inline]
    internal mtd readByte()->u8
    {
        let byte = .peekByte()
        .stream.advance()
        return byte
    }

    #[Swag.Inline]
    internal mtd zapBlanks()
    {
        // RFC 8259 permits only space, tab, line feed and carriage return between values.
        let bytes = .remainingBytes()
        let next  = skipAsciiBlanks(bytes.buffer, bytes.buffer + bytes.count)
        if next != bytes.buffer
        {
            .stream.advance(cast(u64, next - bytes.buffer))
        }
    }

    internal mtd readHexQuad()->u32 fail
    {
        const InvalidHex = "JSON Unicode escape needs four hexadecimal digits"
        let bytes = .remainingBytes()
        let count = Math.min(bytes.count, 4_u64)
        var value = 0_u32
        for index in count
        {
            let byte  = bytes[index]
            let lower = byte | 0x20
            value <<= 4
            if Latin1.isDigit(byte)
            {
                value |= byte - '0'_u8
            }
            else if lower >= 'a' and lower <= 'f'
            {
                value |= 10 + lower - 'a'_u8
            }
            else
            {
                .stream.advance(index + 1)
                fail .getError(InvalidHex)
            }
        }

        .stream.advance(count)
        if count != 4
        {
            fail .getError(InvalidHex)
        }

        return value
    }

    internal mtd readUnicodeEscape()->u32 fail
    {
        let firstCodeUnit = try .readHexQuad()
        if firstCodeUnit >= 0xDC00 and firstCodeUnit <= 0xDFFF
        {
            fail .getError("JSON Unicode escape contains an unpaired low surrogate")
        }

        if firstCodeUnit < 0xD800 or firstCodeUnit > 0xDBFF
        {
            return firstCodeUnit
        }

        // A high surrogate must be followed by a second Unicode escape.
        if .readByte() != '\\' or .readByte() != 'u'
        {
            fail .getError("JSON Unicode escape is missing the low surrogate")
        }

        let lowSurrogate = try .readHexQuad()
        if lowSurrogate < 0xDC00 or lowSurrogate > 0xDFFF
        {
            fail .getError("JSON Unicode escape contains an invalid low surrogate")
        }

        return 0x10000 + ((firstCodeUnit - 0xD800) << 10) + lowSurrogate - 0xDC00
    }

    internal mtd readString(result: maybe *String) fail
    {
        let start = .stream.position()
        try .expectByte('"', "JSON string is missing its opening quote")
        if result
        {
            result.clear()
        }

        let indexed = not .objects.isEmpty()
        let end     = indexed ? cachedValueRange(ref .stringRanges, start).end : 0_u64
        if end
        {
            if result
            {
                result.append(Swag.makeString(.stream.data() + start + 1, end - start - 2))
            }

            .stream.setPosition(end)
            return
        }

        let plain = try .readStringBody(result)

        // Keep only ranges that are large enough to justify indexing instead of rescanning.
        if plain and
           not result and
           not indexed and
           .stream.position() - start >= JsonMinIndexedStringLength + 2
        {
            .stringRanges.add({start: start, end: .stream.position()})
        }
    }

    private mtd readStringBody(result: maybe *String)->bool fail
    {
        let bytes = .remainingBytes()
        let plain = jsonPlainByteCount(bytes)
        if result and plain
        {
            result.append(Swag.makeString(bytes.buffer, plain))
        }

        if plain < bytes.count and bytes[plain] == '"'
        {
            .stream.advance(plain + 1)
            return true
        }

        try .readEscapedStringBody(result, bytes, plain)
        return false
    }

    private mtd readEscapedStringBody(result: maybe *String, bytes: [..] const u8, prefix: u64) fail
    {
        let start = .stream.position()
        var next  = prefix
        while next < bytes.count
        {
            let c = bytes[next]
            next += 1
            if c == '"'
            {
                .stream.setPosition(start + next)
                return
            }

            if not c
            {
                break
            }

            if c < 0x20
            {
                .stream.setPosition(start + next)
                fail .getError("JSON string contains an unescaped control character")
            }

            let code = next < bytes.count ? bytes[next] : 0_u8
            next += next < bytes.count ? 1 : 0
            let ascii = jsonAsciiEscape(code)
            if ascii
            {
                if result
                {
                    result.append(ascii)
                }
            }
            else if code == 'u'
            {
                let remaining = bytes.count - next
                let source    = bytes.buffer + next
                let unit      = remaining >= 4 ? jsonHexQuad(source) : Swag.U32.Max
                var escaped: rune
                if unit <= 0xFFFF and (unit < 0xD800 or unit > 0xDFFF)
                {
                    escaped = cast(rune, unit)
                    next    += 4
                }
                else
                {
                    escaped = jsonSurrogatePair(unit, source, remaining)
                    if escaped
                    {
                        next += 10
                    }
                    else
                    {
                        .stream.setPosition(start + next)
                        escaped = cast(rune, (try .readUnicodeEscape()))
                        next    = .stream.position() - start
                    }
                }

                if result
                {
                    result.append(escaped)
                }
            }
            else
            {
                .stream.setPosition(start + next)
                fail .getError("JSON string contains an unknown escape sequence")
            }

            if next == bytes.count
            {
                break
            }

            let length = jsonPlainByteCount(bytes[next to])
            if result and length
            {
                result.append(Swag.makeString(bytes.buffer + next, length))
            }

            next += length
        }

        .stream.setPosition(start + next)
        fail .getError("JSON string is missing its closing quote")
    }

    internal mtd readLiteral(literal: string) fail
    {
        for c in literal
        {
            if .readByte() != c
            {
                fail .getError("JSON literal is malformed")
            }
        }
    }

    internal mtd skipNumber() fail
    {
        let span = scanJsonNumber(.remainingBytes())
        .stream.advance(span.count)
        if span.problem
        {
            fail .getError(span.problem)
        }
    }

    internal mtd skipValue(depth: u32) fail
    {
        if depth >= 64
        {
            fail .getError("JSON nesting is too deep")
        }

        .zapBlanks()
        switch .peekByte()
        {
        case '"':      try .readString(null)
        case '{', '[': try .skipContainer(.peekByte(), depth + 1)
        case 't':      try .readLiteral("true")
        case 'f':      try .readLiteral("false")
        case 'n':      try .readLiteral("null")
        default:       try .skipNumber()
        }
    }

    // Returns the container that starts at `start`, or an empty range. Reads mostly move forward
    // through the document, so the few ranges after the last one found are tried first.
    private mtd cachedContainerRange(start: u64)->JsonValueRange
    {
        const ForwardProbes = 4_u64
        let ranges   = .containerRanges.toSlice()
        let probeEnd = Math.min(.containerHint + ForwardProbes, ranges.count)
        for index in .containerHint until probeEnd where ranges[index].start == start
        {
            .containerHint = index + 1
            return ranges[index]
        }

        var lower = 0_u64
        var upper = ranges.count
        while lower < upper
        {
            let middle = lower + (upper - lower) / 2
            let range  = ref ranges[middle]
            if range.start == start
            {
                .containerHint = middle + 1
                return deref range
            }

            if range.start < start
            {
                lower = middle + 1
            }
            else
            {
                upper = middle
            }
        }

        return {}
    }

    private func cachedValueRange(ranges: *const Array!{JsonValueRange}, start: u64)->JsonValueRange
    {
        var lower = 0_u64
        var upper = ranges.count
        while lower < upper
        {
            let middle = lower + (upper - lower) / 2
            let range  = ref ranges[middle]
            if range.start == start
            {
                return deref range
            }

            if range.start < start
            {
                lower = middle + 1
            }
            else
            {
                upper = middle
            }
        }

        return {}
    }

    private mtd skipContainer(opening: u8, depth: u32) fail
    {
        let start  = .stream.position()
        let record = .objects.isEmpty()
        if not record
        {
            let end = .cachedContainerRange(start).end
            if end
            {
                .stream.setPosition(end)
                return
            }
        }

        // Record in encounter order to keep the array sorted by start position.
        let index = .containerRanges.count
        if record
        {
            .containerRanges.add({start: start})
        }

        var booleanCount: u64
        var properties:   {first: u64, count: u64}
        .stream.advance()
        if opening == '{'
        {
            properties = try .scanObject(depth)
        }
        else
        {
            booleanCount = try .scanArray(depth)
        }

        if record
        {
            let end        = .stream.position()
            with let range = ref .containerRanges[index]
            {
                .end = end
                .booleanCount  = booleanCount
                .firstProperty = properties.first
                .propertyCount = properties.count
            }
        }
    }

    private mtd scanArray(depth: u32)->u64 fail
    {
        let origin = .stream.position()
        let bytes  = .remainingBytes()
        let end    = bytes.buffer + bytes.count
        var next   = skipAsciiBlanks(bytes.buffer, end)
        if next < end and deref next == ']'
        {
            .stream.advance(cast(u64, next - bytes.buffer) + 1)
            return 0
        }

        if depth < 64 and next < end and (deref next == 't' or deref next == 'f')
        {
            let booleans = scanBooleanPrefix(next, end)
            next = booleans.next
            if booleans.count
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer) + 1)
                return booleans.count
            }
        }

        while true
        {
            let width = depth < 64 ? jsonScalarWidth(next, end) : 0
            if width
            {
                next += width
            }
            else
            {
                // Nested containers still go through their ordinary scanner and range cache.
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                try .skipValue(depth)
                next = bytes.buffer + (.stream.position() - origin)
            }

            next = skipAsciiBlanks(next, end)
            if next == end or deref next != ','
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer) + (next < end ? 1 : 0))
                if next < end and deref next == ']'
                {
                    return 0
                }

                fail .getError("JSON array needs a comma between values")
            }

            next = skipAsciiBlanks(next + 1, end)
            if next < end and deref next == ']'
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                fail .getError("JSON array has a trailing comma")
            }
        }
    }

    // Plain keys borrow the input. Escaped keys borrow stable storage owned by the reader.
    private mtd readObjectKey()->string fail
    {
        try .expectByte('"', "JSON string is missing its opening quote")
        let bytes = .remainingBytes()
        let plain = jsonPlainByteCount(bytes)
        .stream.advance(plain)
        let prefix = Swag.makeString(bytes.buffer, plain)
        if plain < bytes.count and bytes[plain] == '"'
        {
            .stream.advance()
            return prefix
        }

        let scratch = ref .keyScratch
        scratch.clear()
        scratch.append(prefix)
        discard try .readStringBody(scratch)
        let destination = .escapedKeys.reserveInPlace(scratch.count)
        Memory.copy(destination, unwrap scratch.buffer, scratch.count)
        return Swag.makeString(destination, scratch.count)
    }

    // Returns whether `key` already names a property of the object being scanned at `depth`,
    // whose properties start at `base` in the pending list, and registers it otherwise.
    private mtd isDuplicateKey(key: string, base: u64, depth: u32)->bool
    {
        let count = .pendingProperties.count - base
        if count < JsonLinearPropertyLimit
        {
            for property in Swag.makeSlice(.pendingProperties.buffer + base, count) where jsonSameName(property.name, key)
            {
                return true
            }

            return false
        }

        while .scanIndexes.count <= depth
        {
            .scanIndexes.add({})
        }

        let index = ref .scanIndexes[depth]
        if count == JsonLinearPropertyLimit
        {
            index.clear()
            for property in .pendingProperties[base to]
            {
                index.add(property.name, 1)
            }
        }

        let entry = index.findOrAdd(key)
        if entry.value
        {
            return true
        }

        entry.value = 1
        return false
    }

    // Validates the object whose opening brace has been read and appends its properties,
    // contiguous, to the property list. Returns where they are in that list.
    // Validates the object whose opening brace has been read and appends its properties,
    // contiguous, to the property list. Returns where they are in that list.
    private mtd scanObject(depth: u32)->{first: u64, count: u64} fail
    {
        // Common tokens are scanned in place. Anything else goes through the ordinary readers
        // from the same position, which report the same errors.
        let origin = .stream.position()
        let bytes  = .remainingBytes()
        let end    = bytes.buffer + bytes.count
        var next   = skipAsciiBlanks(bytes.buffer, end)
        if next < end and deref next == '}'
        {
            .stream.setPosition(origin + cast(u64, next - bytes.buffer) + 1)
            return {.properties.count, 0}
        }

        // Nested objects push and pop their own properties above this object's.
        let base = .pendingProperties.count
        while true
        {
            var key: string
            let keyWidth = next < end and deref next == '"' ? jsonScalarWidth(next, end) : 0
            if keyWidth > 2
            {
                key  = Swag.makeString(next + 1, keyWidth - 2)
                next += keyWidth
            }
            else
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                key  = try .readObjectKey()
                next = bytes.buffer + (.stream.position() - origin)
            }

            if .isDuplicateKey(key, base, depth)
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                fail .getError("JSON object contains a duplicate property")
            }

            next = skipAsciiBlanks(next, end)
            if next == end or deref next != ':'
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                try .expectByte(':', "JSON property is missing a colon after its name")
            }

            next = skipAsciiBlanks(next + 1, end)
            .pendingProperties.add({name: key, position: origin + cast(u64, next - bytes.buffer)})
            let width = depth < 64 ? jsonScalarWidth(next, end) : 0
            if width
            {
                next += width
            }
            else
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                try .skipValue(depth)
                next = bytes.buffer + (.stream.position() - origin)
            }

            next = skipAsciiBlanks(next, end)
            if next < end and deref next == '}'
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer) + 1)
                let first = .properties.count
                let count = .pendingProperties.count - base
                .properties.add(Swag.makeSlice(.pendingProperties.buffer + base, count))
                .pendingProperties.resize(base)
                return {first, count}
            }

            if next == end or deref next != ','
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                discard .readByte()
                fail .getError("JSON object needs a comma between properties")
            }

            next = skipAsciiBlanks(next + 1, end)
            if next < end and deref next == '}'
            {
                .stream.setPosition(origin + cast(u64, next - bytes.buffer))
                fail .getError("JSON object has a trailing comma")
            }
        }
    }

    internal mtd beginObject() fail
    {
        if .containerDepth == (.containerKinds).count
        {
            fail .getError("JSON nesting is too deep")
        }

        .zapBlanks()
        let start = .stream.position()
        try .expectByte('{', "JSON object is missing its opening brace")
        let contentStart = .stream.position()

        // The outermost object validates and indexes everything it contains once. The objects
        // inside it reuse the properties that scan recorded.
        let outermost = .objects.isEmpty()
        let range     = outermost ? JsonValueRange{} : .cachedContainerRange(start)
        var object: JsonObject
        if range.end
        {
            object.firstProperty = range.firstProperty
            object.propertyCount = range.propertyCount
            object.endPosition   = range.end
        }
        else
        {
            if outermost
            {
                .containerRanges.clear()
                .containerHint = 0
                .stringRanges.clear()
                .properties.clear()
                .pendingProperties.clear()
                .escapedKeys.clear()
            }

            let properties = try .scanObject(1)
            object.firstProperty = properties.first
            object.propertyCount = properties.count
            object.endPosition   = .stream.position()
        }

        if object.propertyCount > JsonLinearPropertyLimit
        {
            for property in .objectProperties(ref object)
            {
                object.index.add(property.name, property.position)
            }
        }

        object.fieldBase = .fieldPositions.count
        .objects.add(#move object)
        .stream.setPosition(contentStart)
        .containerKinds[.containerDepth] = 1
        .containerDepth += 1
    }

    // Starts reading a borrowed JSON buffer.
    mtd startRead(input: [..] const u8) fail
    {
        .stream = ByteStream.openRead(input)
        .input  = Swag.makeSlice(.stream.data(), .stream.length())
        .objects.clear()
        .containerRanges.clear()
        .containerHint = 0
        .stringRanges.clear()
        .properties.clear()
        .pendingProperties.clear()
        .escapedKeys.clear()
        .containerDepth = 0
        let valid = Utf8.validPrefixLength(input)
        if valid != input.count
        {
            .stream.setPosition(valid)
            fail .getError("JSON document is not valid UTF-8")
        }
    }

    // A validated Boolean-only array contains exactly one t or f per element.
    private mtd readCachedBooleanSequence(data: *u8, count: *u64, dynamic: bool)->bool
    {
        let origin = .stream.position()
        let range  = .cachedContainerRange(origin - 1)
        const MinCachedCount = 32
        if range.booleanCount < MinCachedCount or (not dynamic and range.booleanCount != deref count)
        {
            return false
        }

        var target = cast([*] bool, data)
        if dynamic
        {
            let values = cast(*Array!{bool}, data)
            values.grow(range.booleanCount)
            values.count = range.booleanCount
            target       = values.storage()
            deref count  = range.booleanCount
        }

        let input = .stream.data()
        let end   = input + range.end - 1
        var next  = input + origin
        const BlockSize = #sizeof(Math.Simd.U8x16)
        while end - next >= BlockSize
        {
            let block     = Math.Simd.load(next)
            let trueLanes = Math.Simd.bitmask(block == Math.Simd.splat('t'_u8))
            var lanes     = trueLanes | Math.Simd.bitmask(block == Math.Simd.splat('f'_u8))
            while lanes
            {
                deref target = (trueLanes & (1_u32 << Swag.trailingZeros(lanes))) != 0
                target       += 1
                lanes        &= lanes - 1
            }

            next += BlockSize
        }

        while next < end
        {
            let byte = deref next
            if byte == 't' or byte == 'f'
            {
                deref target = byte == 't'
                target       += 1
            }

            next += 1
        }

        .stream.setPosition(range.end - 1)
        return true
    }

    private mtd readPrimitiveSequence!{NT}(data: *u8, count: *u64, dynamic: bool) fail
    {
        #static if NT == bool
        {
            if .readCachedBooleanSequence(data, count, dynamic)
            {
                return
            }
        }

        var values:      Array!{NT}
        var destination: maybe *Array!{NT}
        let basePosition = .stream.position()
        let bytes        = .remainingBytes()
        let sizeBound    = bytes.count / (NT == bool ? 5 : 2) + 1
        if dynamic
        {
            destination      = cast(*Array!{NT}, data)
            values.allocator = destination.allocator
            values.reserve(Math.min(destination.count, sizeBound))
        }
        else
        {
            values.reserve(Math.min(deref count, sizeBound))
        }

        const Signed      = NT == s8 or NT == s16 or NT == s32 or NT == s64
        const Bits        = #sizeof(NT) * 8
        const PositiveMax = Swag.U64.Max >> (64 - Bits + (Signed ? 1 : 0))
        const NegativeMax = Signed ? 1_u64 << (Bits - 1) : 0_u64
        let end  = bytes.buffer + bytes.count
        var next = skipAsciiBlanks(bytes.buffer, end)
        while next < end and deref next != ']'
        {
            if not dynamic and values.count == deref count
            {
                .stream.advance(cast(u64, next - bytes.buffer))
                fail .getError("JSON array is missing its closing bracket")
            }

            #static if NT == bool
            {
                let width = StrConv.booleanLiteralWidth(next, end)
                var value: bool
                if width
                {
                    value = width == 4
                    next  += width
                }
                else
                {
                    .stream.setPosition(basePosition + cast(u64, next - bytes.buffer))
                    value = try .readNative!{bool}()
                    next  = bytes.buffer + (.stream.position() - basePosition)
                    .stream.setPosition(basePosition)
                }

                values.add(value)
                next = skipAsciiBlanks(next, end)
            }
            else if Reflection.isFloat(NT)
            {
                let decimal = scanDecimalFloat(next, end)
                if decimal.end
                {
                    #static if NT == f32
                    {
                        let source = Swag.makeSlice(next, cast(u64, end - next))
                        let length = cast(u32, decimal.end - next)
                        if Math.abs(decimal.value) > Swag.F32.Max
                        {
                            let finish = basePosition + cast(u64, decimal.end - bytes.buffer)
                            values.add(try .roundFloatingValue(decimal.value, source, length, finish))
                        }
                        else
                        {
                            values.add(try StrConv.Atod.roundF32(decimal.value, source, length, {}))
                        }
                    }
                    else
                    {
                        values.add(decimal.value)
                    }

                    next = skipAsciiBlanks(decimal.end, end)
                }
                else
                {
                    let span   = scanJsonNumber(Swag.makeSlice(next, cast(u64, end - next)))
                    let finish = basePosition + cast(u64, next - bytes.buffer) + span.count
                    if span.problem
                    {
                        .stream.setPosition(finish)
                        fail .getError(span.problem)
                    }

                    values.add(try .readFloatToken!{NT}(Swag.makeString(next, span.count), finish))
                    next = skipAsciiBlanks(next + span.count, end)
                }
            }
            else
            {
                let token = scanJsonInteger(next, end, PositiveMax, NegativeMax)
                if not token.end
                {
                    .stream.advance(cast(u64, next - bytes.buffer))
                    try .skipNumber()
                    fail .getError(Format.toString("JSON number cannot be represented as [[%]]", (#typeof(NT)).name))
                }

                #static if Signed
                {
                    values.add(cast(NT, signedDecimalValue(token.value, token.negative)))
                }
                else
                {
                    values.add(cast(NT, token.value))
                }

                next = skipAsciiBlanks(token.end, end)
            }

            if next == end or deref next == ']'
            {
                break
            }

            if deref next != ','
            {
                .stream.advance(cast(u64, next - bytes.buffer) + 1)
                fail .getError("JSON array needs a comma between values")
            }

            next = skipAsciiBlanks(next + 1, end)
            if next < end and deref next == ']'
            {
                .stream.advance(cast(u64, next - bytes.buffer))
                fail .getError("JSON array has a trailing comma")
            }
        }

        .stream.advance(cast(u64, next - bytes.buffer))
        if next == end
        {
            fail .getError("JSON array is missing its closing bracket")
        }

        // The closing bracket has been validated. Leave it for endSequence to consume.
        if destination
        {
            deref count = values.count
            if values.count <= destination.capacity
            {
                destination.clear()
                destination.add(values.toSlice())
            }
            else
            {
                destination.free()
                deref destination = #nodrop #move values
            }
        }
        else
        {
            if values.count != deref count
            {
                fail .getError("JSON array has fewer values than its destination")
            }

            if values.count
            {
                Memory.copy(data, values.storage(), values.count * #sizeof(NT))
            }
        }
    }

    private mtd tryReadPrimitiveSequence(type: maybe typeinfo, data: *u8, count: *u64)->bool fail
    {
        let dynamicType = Reflection.dynamicArrayElementType(type)
        let candidate   = dynamicType orelse type
        if not candidate
        {
            return false
        }

        let elementType = Reflection.resolveAliases(candidate)
        if not Reflection.isNative(elementType)
        {
            return false
        }

        let nativeType = assume cast(*const TypeInfoNative, elementType)
        let dynamic    = dynamicType != null
        switch nativeType.nativeKind
        {
        case .Bool: try .readPrimitiveSequence!{bool}(data, count, dynamic)
        case .S8:   try .readPrimitiveSequence!{s8}(data, count, dynamic)
        case .S16:  try .readPrimitiveSequence!{s16}(data, count, dynamic)
        case .S32:  try .readPrimitiveSequence!{s32}(data, count, dynamic)
        case .S64:  try .readPrimitiveSequence!{s64}(data, count, dynamic)
        case .U8:   try .readPrimitiveSequence!{u8}(data, count, dynamic)
        case .U16:  try .readPrimitiveSequence!{u16}(data, count, dynamic)
        case .U32:  try .readPrimitiveSequence!{u32}(data, count, dynamic)
        case .U64:  try .readPrimitiveSequence!{u64}(data, count, dynamic)
        case .F32:  try .readPrimitiveSequence!{f32}(data, count, dynamic)
        case .F64:  try .readPrimitiveSequence!{f64}(data, count, dynamic)
        default:    return false
        }

        return true
    }

    // Visits the elements of a root array or of the named array in a root object.
    //
    // Each callback reads one value from this reader and returns whether to continue.
    // Returning false stops immediately, leaving the rest of the input unvalidated.
    // With no early stop, validates the whole root and returns whether the array was found.
    // A named property must occur at most once and must be an array.
    mtd visitArray(input: [..] const u8, property: string, visit: func||(*Json)->bool fail)->bool fail
    {
        try .startRead(input)
        .zapBlanks()
        if .peekByte() == '['
        {
            if try .visitSequence(visit)
            {
                try .endRoot()
            }

            return true
        }

        try .expectByte('{', "JSON document needs an object or array")
        .zapBlanks()
        var found = false
        if .peekByte() != '}'
        {
            for
            {
                var name: Core.String
                try .readString(ref name)
                .zapBlanks()
                try .expectByte(':', "JSON property is missing a colon after its name")
                if name == property
                {
                    if found
                    {
                        fail .getError("JSON array property occurs more than once")
                    }

                    found = true
                    if not (try .visitSequence(visit))
                    {
                        return true
                    }
                }
                else
                {
                    try .skipValue(1)
                }

                .zapBlanks()
                if .peekByte() == '}'
                {
                    break
                }

                try .expectByte(',', "JSON object needs a comma between properties")
                .zapBlanks()
            }
        }

        .stream.advance()
        try .endRoot()
        return found
    }

    private mtd visitSequence(visit: func||(*Json)->bool fail)->bool fail
    {
        var index: u64
        discard try .beginSequence(null, null, ref index)
        while .toNextSequenceElement(ref index)
        {
            try .beginValue()
            let start = .stream.position()
            if not (try visit(me))
            {
                return false
            }

            if .stream.position() <= start
            {
                fail .getError("JSON array visitor did not consume a value")
            }
        }

        try .endSequence()
        return true
    }

    // Begins an array.
    mtd beginSequence(type: maybe typeinfo, data: maybe *u8, count: *u64)->bool fail
    {
        .zapBlanks()
        try .expectByte('[', "JSON array is missing its opening bracket")
        if .containerDepth == (.containerKinds).count
        {
            fail .getError("JSON nesting is too deep")
        }

        let treated = data and (try .tryReadPrimitiveSequence(type, data, count))
        let index   = .containerDepth
        .containerKinds[index] = 0
        .firstValues[index]    = true
        .containerDepth        += 1
        return treated
    }

    // Ends an array and rejects extra or trailing values.
    mtd endSequence() fail
    {
        // A recoverable element error can leave the cursor before the closing bracket.
        .containerDepth -= 1
        .zapBlanks()
        try .expectByte(']', "JSON array is missing its closing bracket")
    }

    // Returns whether another array element remains.
    mtd toNextSequenceElement(_: *u64)->bool
    {
        .zapBlanks()
        return .peekByte() != ']'
    }

    // Begins the JSON document.
    mtd beginRoot() fail {}

    // Ends the JSON document and rejects non-whitespace trailing data.
    mtd endRoot() fail
    {
        .zapBlanks()
        if .stream.position() != .stream.length()
        {
            fail .getError("JSON document has trailing data")
        }
    }

    // Begins an object section.
    mtd beginSection(_: SectionKind) fail => try .beginObject()

    // Ends an object section.
    mtd endSection() fail
    {
        let object = .objects.backPtr()
        .stream.setPosition(object.endPosition)
        .fieldPositions.count = object.fieldBase
        .objects.removeBack()
        .containerDepth -= 1
    }

    // Begins a reflected struct object.
    mtd beginStruct(_: maybe typeinfo, _: maybe *const u8)->bool fail
    {
        try .beginObject()
        return false
    }

    // Ends a reflected struct object.
    mtd endStruct() fail => try .endSection()

    // Finds a property by name in the current object.
    mtd beginElement(val: TypeValue)->bool fail
    {
        if not .containerDepth
        {
            fail .getError("JSON property is outside an object")
        }

        if .containerKinds[.containerDepth - 1] != 1
        {
            fail .getError("JSON named property is inside an array")
        }

        let object   = .objects.backPtr()
        let position = .findProperty(object, wireFieldKey(val))
        if not position
        {
            .stream.setPosition(object.endPosition)
            return false
        }

        .stream.setPosition(position)
        return true
    }

    // Completes a property.
    mtd endElement(_: TypeValue) fail {}

    // Resolves the fields of `plan` against the properties of the object just begun, so each
    // field is then found by its index with [[Core.Serialization.Read.Json.beginPlanField]]
    // instead of by its name.
    #[Swag.NoDoc]
    mtd matchPlanFields(plan: *const Plan)
    {
        let object = .objects.backPtr()
        let base   = object.fieldBase
        .fieldPositions.resize(base + plan.fields.count)
        let positions = .fieldPositions.storage() + base
        for property in .objectProperties(object)
        {
            let field = plan.keyToIndex.tryFind(property.name)
            if field
            {
                positions[field.value] = property.position
            }
        }
    }

    // Finds the field `index` of the plan given to [[Core.Serialization.Read.Json.matchPlanFields]]
    // in the current object, as [[Core.Serialization.Read.Json.beginElement]] does by name.
    #[Swag.NoDoc]
    mtd beginPlanField(index: u64)->bool fail
    {
        if not .containerDepth
        {
            fail .getError("JSON property is outside an object")
        }

        if .containerKinds[.containerDepth - 1] != 1
        {
            fail .getError("JSON named property is inside an array")
        }

        let object   = .objects.backPtr()
        let position = .fieldPositions[object.fieldBase + index]
        if not position
        {
            .stream.setPosition(object.endPosition)
            return false
        }

        .stream.setPosition(position)
        return true
    }

    // Begins a value, consuming the separator required by an enclosing array.
    mtd beginValue() fail
    {
        if not .containerDepth
        {
            return
        }

        let index = .containerDepth - 1
        if .containerKinds[index] != 0
        {
            return
        }

        .zapBlanks()
        if .firstValues[index]
        {
            .firstValues[index] = false
            return
        }

        try .expectByte(',', "JSON array needs a comma between values")
        .zapBlanks()
        if .peekByte() == ']'
        {
            fail .getError("JSON array has a trailing comma")
        }
    }

    // Completes a value.
    mtd endValue() fail {}

    private mtd readIntegerMagnitude(positiveMax, negativeMax: u64, message: string)->{value: u64, negative: bool} fail
    {
        let bytes = .remainingBytes()
        let token = scanJsonInteger(bytes.buffer, bytes.buffer + bytes.count, positiveMax, negativeMax)
        if not token.end
        {
            try .skipNumber()
            fail .getError(message)
        }

        .stream.advance(cast(u64, token.end - bytes.buffer))
        return {value: token.value, negative: token.negative}
    }

    private mtd readSignedInteger(maximum: u64, message: string)->s64 fail
    {
        let {value, negative} = try .readIntegerMagnitude(maximum, maximum + 1, message)
        return signedDecimalValue(value, negative)
    }

    private mtd readInteger!{NT}()->NT fail
    {
        #static switch NT
        {
        case s8:  return cast(s8, (try .readSignedInteger(Swag.S8.Max, "JSON number cannot be represented as s8")))
        case s16: return cast(s16, (try .readSignedInteger(Swag.S16.Max, "JSON number cannot be represented as s16")))
        case s32: return cast(s32, (try .readSignedInteger(Swag.S32.Max, "JSON number cannot be represented as s32")))
        case s64: return try .readSignedInteger(Swag.S64.Max, "JSON number cannot be represented as s64")
        case u8:  return cast(u8, (try .readIntegerMagnitude(Swag.U8.Max, 0, "JSON number cannot be represented as u8")).value)
        case u16: return cast(u16, (try .readIntegerMagnitude(Swag.U16.Max, 0, "JSON number cannot be represented as u16")).value)
        case u32: return cast(u32, (try .readIntegerMagnitude(Swag.U32.Max, 0, "JSON number cannot be represented as u32")).value)
        case u64: return (try .readIntegerMagnitude(Swag.U64.Max, 0, "JSON number cannot be represented as u64")).value
        }
    }

    #[Swag.NoDoc]
    mtd roundFloatingValue(value: f64, source: [..] const u8, length: u32, endPosition: u64)->f32 fail
    {
        var overflow: bool
        let rounded = try StrConv.Atod.roundF32WithOverflow(value, source, length, ref overflow)
        if overflow
        {
            .stream.setPosition(endPosition)
            fail .getError("JSON number cannot be represented as [[f32]]")
        }

        return rounded
    }

    private mtd readFloatToken!{NT}(token: string, endPosition: u64)->NT fail
    {
        let parsed = try StrConv.parseF64Invariant(token)
        if parsed.eat != token.count or parsed.ovf
        {
            .stream.setPosition(endPosition)
            fail .getError(Format.toString("JSON number cannot be represented as [[%]]", (#typeof(NT)).name))
        }

        #static if NT == f32
        {
            return try .roundFloatingValue(parsed.value, cast([..] const u8, token), parsed.eat, endPosition)
        }
        else
        {
            return parsed.value
        }
    }

    private mtd readFloatingValue!{NT}()->NT fail
    {
        let start   = .stream.position()
        let bytes   = .remainingBytes()
        let decimal = scanDecimalFloat(bytes.buffer, bytes.buffer + bytes.count)
        if decimal.end
        {
            let length = cast(u32, decimal.end - bytes.buffer)
            .stream.advance(length)
            #static if NT == f32
            {
                if Math.abs(decimal.value) > Swag.F32.Max
                {
                    return try .roundFloatingValue(decimal.value, bytes, length, start + length)
                }

                return try StrConv.Atod.roundF32(decimal.value, bytes, length, {})
            }
            else
            {
                return decimal.value
            }
        }

        try .skipNumber()
        let end   = .stream.position()
        let token = Swag.makeString(.stream.data() + start, end - start)
        return try .readFloatToken!{NT}(token, end)
    }

    #[Swag.NoDoc]
    mtd readF32Value()->f32 fail => try .readFloatingValue!{f32}()

    #[Swag.NoDoc]
    mtd readF64Value()->f64 fail => try .readFloatingValue!{f64}()

    // Reads a native value at the current JSON position.
    mtd readNative!{NT}()->NT fail
    {
        .zapBlanks()
        #static switch NT
        {
        case bool:
            if .peekByte() == 't'
            {
                try .readLiteral("true")
                return true
            }

            if .peekByte() == 'f'
            {
                try .readLiteral("false")
                return false
            }

            fail .getError("JSON Boolean value must be true or false")

        case Core.String:
            if .peekByte() == 'n'
            {
                try .readLiteral("null")
                var result: #returntype
                return result
            }

            var result: #returntype
            try .readString(ref result)
            return result

        case s8, s16, s32, s64, u8, u16, u32, u64:
            return try .readInteger!{NT}()

        case f32:
            return try .readF32Value()

        case f64:
            return try .readF64Value()
        }
    }
}
