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
private func jsonHexQuad(bytes: [..] const u8, start: u64)->u32
{
    const High = 0x8080_8080_u32
    let word = Math.nativeToLittleEndian(Slice.loadAt!{u32}(bytes, start))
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

// Returns the character of the pair whose digits start at `start` with those of `upper`.
//
// Returns zero when the pair is malformed; the scalar reader reports the exact error.
#[Swag.Inline]
private func jsonSurrogatePair(upper: u32, bytes: [..] const u8, start: u64)->rune
{
    if upper < 0xD800 or
       upper >= 0xDC00 or
       bytes.count - start < 10 or
       bytes[start + 4] != '\\' or
       bytes[start + 5] != 'u'
    {
        return 0
    }

    let lower = jsonHexQuad(bytes, start + 6)
    if lower < 0xDC00 or lower > 0xDFFF
    {
        return 0
    }

    return cast(rune, 0x10000 + ((upper - 0xD800) << 10) + lower - 0xDC00)
}

#[Swag.Inline]
private func skipJsonDigits(bytes: [..] const u8, start: u64)->u64
{
    var next = start

    #static if not BIG_ENDIAN
    {
        while bytes.count - next >= #sizeof(u64)
        {
            let nonDigits = decimalNonDigitMask(Slice.loadAt!{u64}(bytes, next))
            if nonDigits
            {
                return next + Swag.trailingZeros(nonDigits) / 8
            }

            next += #sizeof(u64)
        }
    }

    while next < bytes.count and Latin1.isDigit(bytes[next])
    {
        next += 1
    }

    return next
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

// Returns the width of a valid number, Boolean, null or short string without escapes at `start`,
// or zero for any other value, which the ordinary readers then handle. A string long enough to
// be indexed by the reader is left to them as well.
private func jsonScalarWidth(bytes: [..] const u8, start: u64)->u64
{
    if start == bytes.count
    {
        return 0
    }

    let first = bytes[start]
    if first == '"'
    {
        let text  = bytes[start + 1 until start + 1 + Math.min(bytes.count - start - 1, JsonMinIndexedStringLength)]
        let plain = jsonPlainByteCount(text)
        return plain < text.count and text[plain] == '"' ? plain + 2 : 0
    }

    if first == 't' or first == 'f' or first == 'n'
    {
        return StrConv.booleanLiteralWidth(bytes[start until], includeNull: true)
    }

    if first == '-' or Latin1.isDigit(first)
    {
        let span = scanJsonNumber(bytes[start until])
        return span.problem ? 0 : span.count
    }

    return 0
}

// Consumes the valid Boolean values and their commas that start at `start`. A nonzero count means
// the entire array was Boolean; otherwise the ordinary scanner resumes at the next value.
private func scanBooleanPrefix(bytes: [..] const u8, start: u64)->struct {next, count: u64}
{
    var next  = start
    var count = 0_u64
    for
    {
        let width = StrConv.booleanLiteralWidth(bytes[next until])
        if not width
        {
            break
        }

        let afterValue = skipAsciiBlanks(bytes, next + width)
        if afterValue == bytes.count
        {
            break
        }

        if bytes[afterValue] == ']'
        {
            return {next: afterValue, count: count + 1}
        }

        if bytes[afterValue] != ','
        {
            break
        }

        let afterComma = skipAsciiBlanks(bytes, afterValue + 1)
        if afterComma < bytes.count and bytes[afterComma] == ']'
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
        using source:      Serialization.DocumentSource          // What it reads.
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

    private mtd const isInObject()->bool => .containerDepth != 0 and .containerKinds[.containerDepth - 1] == 1

    // Checks that every property of the current object is named in `names`.
    //
    // Matches decoded names case-sensitively without moving the read position. An empty object
    // returns true. Returns false outside an open object, including while reading an array.
    mtd const objectHasOnlyProperties(names: [..] const string)->bool
    {
        if not .isInObject()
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
        where ends me
    {
        if not .isInObject()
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
        return cast(string, .bytes()[start until .stream.position()])
    }

    internal mtd const objectProperties(object: *const JsonObject)->[..] const JsonProperty
        => .properties.toSlice()[object.firstProperty until object.firstProperty + object.propertyCount]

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
        return textSyntaxError(message, .bytes(), .stream.position())
    }

    #[Swag.Inline]
    internal mtd expectByte(expected: u8, message: string) fail
    {
        if .readByte() != expected
        {
            fail .getError(message)
        }
    }

    // Returns the document. A place in it is a position of the stream.
    #[Swag.Inline]
    private mtd const bytes()->[..] const u8
        where result from me => .input orelse []

    // The cursor helpers below are the stream's own, specialized for reading on hot paths.
    #[Swag.Inline]
    internal mtd remainingBytes()->[..] const u8
        where result from me => .bytes()[.stream.seek until]

    #[Swag.Inline]
    internal mtd peekByte()->u8
    {
        let bytes    = .bytes()
        let position = .stream.seek
        return position < bytes.count ? bytes[position] : 0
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
        let start = .stream.seek
        let next  = skipAsciiBlanks(.bytes(), start)
        if next != start
        {
            .stream.setPosition(next)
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
        where ends .stringRanges
        where ends result
    {
        let start = .stream.position()
        try .expectByte('"', "JSON string is missing its opening quote")
        if result
        {
            result.clear()
        }

        let indexed = not .objects.isEmpty()
        let cached  = indexed ? rangeIndex(.stringRanges.toSlice(), start) : Swag.U64.Max
        if cached != Swag.U64.Max
        {
            let end = .stringRanges[cached].end
            if result
            {
                result.append(cast(string, .bytes()[start + 1 until end - 1]))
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
            result.append(cast(string, bytes[until plain]))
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
                let unit      = remaining >= 4 ? jsonHexQuad(bytes, next) : Swag.U32.Max
                var escaped: rune
                if unit <= 0xFFFF and (unit < 0xD800 or unit > 0xDFFF)
                {
                    escaped = cast(rune, unit)
                    next    += 4
                }
                else
                {
                    escaped = jsonSurrogatePair(unit, bytes, next)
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
                result.append(cast(string, bytes[next until next + length]))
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
        where ends me
    {
        if depth >= 64
        {
            fail .getError("JSON nesting is too deep")
        }

        .zapBlanks()
        let opening = .peekByte()
        if opening == '{' or opening == '['
        {
            try .skipContainer(opening, depth + 1)
        }
        else
        {
            try .skipScalar(opening)
        }
    }

    // Skips a scalar value from its opening byte.
    internal mtd skipScalar(opening: u8) fail
        where ends .stringRanges
    {
        switch opening
        {
        case '"': try .readString(null)
        case 't': try .readLiteral("true")
        case 'f': try .readLiteral("false")
        case 'n': try .readLiteral("null")
        default:  try .skipNumber()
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

        let index = rangeIndex(ranges, start)
        if index == Swag.U64.Max
        {
            return {}
        }

        .containerHint = index + 1
        return ranges[index]
    }

    // Returns the index of the range that starts at `start` in a list sorted by start position, or
    // `U64.Max` when there is none.
    private func rangeIndex(ranges: [..] const JsonValueRange, start: u64)->u64
    {
        var lower = 0_u64
        var upper = ranges.count
        while lower < upper
        {
            let middle = lower + (upper - lower) / 2
            if ranges[middle].start == start
            {
                return middle
            }

            if ranges[middle].start < start
            {
                lower = middle + 1
            }
            else
            {
                upper = middle
            }
        }

        return Swag.U64.Max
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
        var properties:   struct {first: u64, count: u64}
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
        let bytes = .bytes()
        var next  = skipAsciiBlanks(bytes, .stream.position())
        if next < bytes.count and bytes[next] == ']'
        {
            .stream.setPosition(next + 1)
            return 0
        }

        if depth < 64 and next < bytes.count and (bytes[next] == 't' or bytes[next] == 'f')
        {
            let booleans = scanBooleanPrefix(bytes, next)
            next = booleans.next
            if booleans.count
            {
                .stream.setPosition(next + 1)
                return booleans.count
            }
        }

        for
        {
            let width = depth < 64 ? jsonScalarWidth(bytes, next) : 0
            if width
            {
                next += width
            }
            else
            {
                // Nested containers still go through their ordinary scanner and range cache.
                .stream.setPosition(next)
                try .skipValue(depth)
                next = .stream.position()
            }

            next = skipAsciiBlanks(bytes, next)
            if next == bytes.count or bytes[next] != ','
            {
                .stream.setPosition(next < bytes.count ? next + 1 : next)
                if next < bytes.count and bytes[next] == ']'
                {
                    return 0
                }

                fail .getError("JSON array needs a comma between values")
            }

            next = skipAsciiBlanks(bytes, next + 1)
            if next < bytes.count and bytes[next] == ']'
            {
                .stream.setPosition(next)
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
        let prefix = cast(string, bytes[until plain])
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
        Slice.copy(destination, scratch.toSlice())
        return cast(string, destination)
    }

    // Returns whether `key` already names a property of the object being scanned at `depth`,
    // whose properties start at `base` in the pending list, and registers it otherwise.
    private mtd isDuplicateKey(key: string, base: u64, depth: u32)->bool
    {
        let count = .pendingProperties.count - base
        if count < JsonLinearPropertyLimit
        {
            for property in .pendingProperties.toSlice()[base until] where jsonSameName(property.name, key)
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
    private mtd scanObject(depth: u32)->struct {first: u64, count: u64} fail
    {
        // Common tokens are scanned in place. Anything else goes through the ordinary readers
        // from the same position, which report the same errors.
        let bytes = .bytes()
        var next  = skipAsciiBlanks(bytes, .stream.position())
        if next < bytes.count and bytes[next] == '}'
        {
            .stream.setPosition(next + 1)
            return {.properties.count, 0}
        }

        // Nested objects push and pop their own properties above this object's.
        let base = .pendingProperties.count
        for
        {
            var key: string
            let keyWidth = next < bytes.count and bytes[next] == '"' ? jsonScalarWidth(bytes, next) : 0
            if keyWidth > 2
            {
                key  = cast(string, bytes[next + 1 until next + keyWidth - 1])
                next += keyWidth
            }
            else
            {
                .stream.setPosition(next)
                key  = try .readObjectKey()
                next = .stream.position()
            }

            if .isDuplicateKey(key, base, depth)
            {
                .stream.setPosition(next)
                fail .getError("JSON object contains a duplicate property")
            }

            next = skipAsciiBlanks(bytes, next)
            if next == bytes.count or bytes[next] != ':'
            {
                .stream.setPosition(next)
                try .expectByte(':', "JSON property is missing a colon after its name")
            }

            next = skipAsciiBlanks(bytes, next + 1)
            .pendingProperties.add({name: key, position: next})
            let width = depth < 64 ? jsonScalarWidth(bytes, next) : 0
            if width
            {
                next += width
            }
            else
            {
                .stream.setPosition(next)
                try .skipValue(depth)
                next = .stream.position()
            }

            next = skipAsciiBlanks(bytes, next)
            if next < bytes.count and bytes[next] == '}'
            {
                .stream.setPosition(next + 1)
                let first = .properties.count
                let count = .pendingProperties.count - base
                .properties.add(.pendingProperties.toSlice()[base until])
                .pendingProperties.resize(base)
                return {first, count}
            }

            if next == bytes.count or bytes[next] != ','
            {
                .stream.setPosition(next)
                discard .readByte()
                fail .getError("JSON object needs a comma between properties")
            }

            next = skipAsciiBlanks(bytes, next + 1)
            if next < bytes.count and bytes[next] == '}'
            {
                .stream.setPosition(next)
                fail .getError("JSON object has a trailing comma")
            }
        }
    }

    internal mtd beginObject() fail
        where ends me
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
                .clearScan()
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

    // Forgets everything the scan of the last outermost object recorded.
    private mtd clearScan()
    {
        .containerRanges.clear()
        .containerHint = 0
        .stringRanges.clear()
        .properties.clear()
        .pendingProperties.clear()
        .escapedKeys.clear()
    }

    // Starts reading a borrowed JSON buffer.
    mtd startRead(input: [..] const u8) fail
        where .source keeps input
        where ends me
    {
        .stream = ByteStream.openRead(input)
        .input  = input
        .objects.clear()
        .clearScan()
        .containerDepth = 0
        let valid = Utf8.validPrefixLength(input)
        if valid != input.count
        {
            .stream.setPosition(valid)
            fail .getError("JSON document is not valid UTF-8")
        }
    }

    // Returns the count of values of the array of Boolean literals whose opening bracket has been read, when it was
    // validated and is worth reading in blocks, or zero.
    internal mtd cachedBooleanCount()->u64
    {
        const MinCachedCount = 32
        let count = .cachedContainerRange(.stream.position() - 1).booleanCount
        return count >= MinCachedCount ? count : 0
    }

    // Reads all the values of the array that [[cachedBooleanCount]] counted, and leaves its closing bracket unread.
    // A validated Boolean-only array contains exactly one t or f per element.
    internal mtd readCachedBooleans(values: [..] bool)
    {
        let origin = .stream.position()
        let bytes  = .bytes()[until .cachedContainerRange(origin - 1).end - 1]
        var next   = origin
        var target: u64
        const BlockSize = #sizeof(Math.Simd.U8x16)
        while bytes.count - next >= BlockSize
        {
            let block     = Slice.loadAt!{Math.Simd.U8x16}(bytes, next)
            let trueLanes = Math.Simd.bitmask(block == Math.Simd.splat('t'_u8))
            var lanes     = trueLanes | Math.Simd.bitmask(block == Math.Simd.splat('f'_u8))
            while lanes
            {
                values[target] = (trueLanes & (1_u32 << Swag.trailingZeros(lanes))) != 0
                target         += 1
                lanes          &= lanes - 1
            }

            next += BlockSize
        }

        while next < bytes.count
        {
            let byte = bytes[next]
            if byte == 't' or byte == 'f'
            {
                values[target] = byte == 't'
                target         += 1
            }

            next += 1
        }

        .stream.setPosition(bytes.count)
    }

    // Reads all the values of an array of native values into `values`, and leaves its closing bracket unread. More than
    // `limit` values are an error.
    internal mtd readPrimitiveValues!{NT}(values: *Array!{NT}, limit: u64) fail
        where ends values
    {
        let bytes = .bytes()
        var next  = skipAsciiBlanks(bytes, .stream.position())
        while next < bytes.count and bytes[next] != ']'
        {
            if values.count == limit
            {
                .stream.setPosition(next)
                fail .getError("JSON array is missing its closing bracket")
            }

            #static if NT == bool
            {
                let width = StrConv.booleanLiteralWidth(bytes[next until])
                if not width
                {
                    // Reports the malformed literal.
                    .stream.setPosition(next)
                    discard try .readNative!{bool}()
                }

                values.add(width == 4)
                next += width
            }
            else if Reflection.isFloat(NT)
            {
                let decimal = scanDecimalFloat(bytes, next)
                if decimal.end
                {
                    values.add(try .narrowDecimal!{NT}(decimal.value, next, decimal.end))
                    next = decimal.end
                }
                else
                {
                    let span = scanJsonNumber(bytes[next until])
                    if span.problem
                    {
                        .stream.setPosition(next + span.count)
                        fail .getError(span.problem)
                    }

                    values.add(try .readFloatToken!{NT}(next, next + span.count))
                    next += span.count
                }
            }
            else
            {
                let token = scanTypedInteger!{NT}(bytes, next, true)
                if not token.end
                {
                    .stream.setPosition(next)
                    try .skipNumber()
                    fail .getError(Format.toString("JSON number cannot be represented as [[%]]", (#typeof(NT)).name))
                }

                values.add(token.value)
                next = token.end
            }

            next = skipAsciiBlanks(bytes, next)
            if next == bytes.count or bytes[next] == ']'
            {
                break
            }

            if bytes[next] != ','
            {
                .stream.setPosition(next + 1)
                fail .getError("JSON array needs a comma between values")
            }

            next = skipAsciiBlanks(bytes, next + 1)
            if next < bytes.count and bytes[next] == ']'
            {
                .stream.setPosition(next)
                fail .getError("JSON array has a trailing comma")
            }
        }

        .stream.setPosition(next)
        if next == bytes.count
        {
            fail .getError("JSON array is missing its closing bracket")
        }
    }

    // Visits the elements of a root array or of the named array in a root object.
    //
    // Each callback reads one value from this reader and returns whether to continue.
    // Returning false stops immediately, leaving the rest of the input unvalidated.
    // With no early stop, validates the whole root and returns whether the array was found.
    // A named property must occur at most once and must be an array.
    mtd visitArray(input: [..] const u8, property: string, visit: func||(*Json)->bool fail)->bool fail
        where .pendingProperties keeps input
        where .properties keeps input
        where .scanIndexes keeps input
        where .source keeps input
        where ends me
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

    // Opens an array whose bracket has been read.
    internal mtd enterSequence()
    {
        let index = .containerDepth
        .containerKinds[index] = 0
        .firstValues[index]    = true
        .containerDepth        += 1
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
    mtd beginSection(_: SectionKind)->void fail
        where ends me => try .beginObject()

    // Ends an object section.
    mtd endSection() fail
        where ends .objects
    {
        let object = .objects.backPtr()
        .stream.setPosition(object.endPosition)
        .fieldPositions.count = object.fieldBase
        .objects.removeBack()
        .containerDepth -= 1
    }

    // Begins a reflected struct object.
    mtd beginStruct(_: maybe typeinfo, _: maybe *const u8)->bool fail
        where ends me
    {
        try .beginObject()
        return false
    }

    // Ends a reflected struct object.
    mtd endStruct()->void fail
        where ends .objects => try .endSection()

    // Finds a property by name in the current object.
    mtd beginElement(val: TypeValue)->bool fail
    {
        try .requireObject()
        return .moveToProperty(.findProperty(.objects.backPtr(), wireFieldKey(val)))
    }

    private mtd requireObject() fail
    {
        if not .containerDepth
        {
            fail .getError("JSON property is outside an object")
        }

        if .containerKinds[.containerDepth - 1] != 1
        {
            fail .getError("JSON named property is inside an array")
        }
    }

    // Moves to the value of a property at `position`. A property the object does not have is at zero:
    // it moves to the end of the object and returns false.
    private mtd moveToProperty(position: u64)->bool
    {
        .stream.setPosition(position ? position : .objects.back().endPosition)
        return position != 0
    }

    // Completes a property.
    mtd endElement(_: TypeValue) fail {}

    // Resolves the fields of `plan` against the properties of the object just begun, so each
    // field is then found by its index with [[Core.Serialization.Read.Json.beginPlanField]]
    // instead of by its name.
    #[Swag.NoDoc]
    mtd matchPlanFields(plan: *const Plan)
        where ends .fieldPositions
    {
        let object = .objects.backPtr()
        let base   = object.fieldBase
        .fieldPositions.resize(base + plan.fields.count)
        let positions = .fieldPositions.toSlice()[base until]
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
        try .requireObject()
        return .moveToProperty(.fieldPositions[.objects.back().fieldBase + index])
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

    private mtd readIntegerMagnitude(positiveMax, negativeMax: u64, message: string)->struct {value: u64, negative: bool} fail
    {
        let token = scanDecimalInteger(.bytes(), .stream.position(), positiveMax, negativeMax, true)
        if not token.end
        {
            try .skipNumber()
            fail .getError(message)
        }

        .stream.setPosition(token.end)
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

    // Converts `value`, scanned from the digits between `start` and `end`, to `NT`. An overflow is
    // reported past the number.
    #[Swag.Inline]
    private mtd narrowDecimal!{NT}(value: f64, start, end: u64)->NT fail
    {
        #static if NT == f32
        {
            var overflow: bool
            let result = try StrConv.Atod.roundF32WithOverflow(value, .bytes()[start until end], cast(u32, end - start), {}, ref overflow)
            if overflow
            {
                .stream.setPosition(end)
                fail .getError("JSON number cannot be represented as [[f32]]")
            }

            return result
        }
        else
        {
            return value
        }
    }

    // Reads the valid number between `start` and `end` that the fast scan left aside.
    private mtd readFloatToken!{NT}(start, end: u64)->NT fail
    {
        let token  = cast(string, .bytes()[start until end])
        let parsed = try StrConv.parseF64Invariant(token)
        if parsed.eat != token.count or parsed.ovf
        {
            .stream.setPosition(end)
            fail .getError(Format.toString("JSON number cannot be represented as [[%]]", (#typeof(NT)).name))
        }

        return try .narrowDecimal!{NT}(parsed.value, start, end)
    }

    private mtd readFloatingValue!{NT}()->NT fail
    {
        let start   = .stream.position()
        let decimal = scanDecimalFloat(.bytes(), start)
        if decimal.end
        {
            .stream.setPosition(decimal.end)
            return try .narrowDecimal!{NT}(decimal.value, start, decimal.end)
        }

        try .skipNumber()
        return try .readFloatToken!{NT}(start, .stream.position())
    }

    #[Swag.NoDoc]
    mtd readF32Value()->f32 fail => try .readFloatingValue!{f32}()

    #[Swag.NoDoc]
    mtd readF64Value()->f64 fail => try .readFloatingValue!{f64}()

    // Reads a native value at the current JSON position.
    mtd readNative!{NT}()->NT fail
        where ends .stringRanges
        where drops NT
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
