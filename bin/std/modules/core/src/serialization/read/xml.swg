#global namespace Serialization
#global namespace Read

using Swag, Core.Errors

// Reads XML whose element order matches the serialized Swag type.
//
// Every struct field is an element named after the field, and the document root is one more
// element around them, whatever its name, after an optional `<?xml ...?>` declaration. A
// sequence holds native values separated by blanks. Signed integers also accept the current
// culture's sign characters for compatibility with documents written by earlier encoders.
// Floating-point values accept the explicit spellings `+Inf`, `-Inf` and `NaN`.
// By default, unknown, missing, and reordered elements fail. In permissive mode a missing field
// keeps its initialized value, and a bad field payload can be discarded when its tags match.
// The input slice is borrowed until decoding completes.
public struct Xml
{
    internal
    {
        stream:    ByteStream         // Input cursor.
        stackTags: Array!{string}     // Borrowed open element names.
    }
}

public impl Xml
{
    // Returns zero because XML has no stream-level schema version.
    mtd version()->u32 => 0

    // Returns true, because XML is a textual format.
    mtd isTextual()->bool => true

    internal mtd readTag()->string fail
    {
        .zapBlanks()

        let bytes = .stream.remainingBytes()
        if not bytes.count or bytes[0] != '<'
        {
            .stream.advance()
            fail .getError("malformed tag, missing opening [[<]]")
        }

        var end = 1_u64
        while end < bytes.count and bytes[end] and bytes[end] != '>'
        {
            end += 1
        }

        let stopped = end < bytes.count
        .stream.advance(end + (stopped ? 1 : 0))
        if not stopped or bytes[end] != '>'
        {
            fail .getError("malformed tag, missing closing [[>]]")
        }

        let rawTag = Swag.makeString(bytes.buffer + 1, end - 1)
        let tag    = Latin1.trim(rawTag)
        if rawTag != tag
        {
            fail .getError("XML tag cannot contain surrounding whitespace")
        }

        let name = tag.count and tag[0] == '/' ? tag[1 to] : tag
        if not xmlIsName(name)
        {
            fail .getError("XML tag name needs to match the XML 1.0 Name production")
        }

        return tag
    }

    internal mtd readStartTag()->string fail
    {
        let tag = try .readTag()
        .stackTags.add(tag)
        return tag
    }

    internal mtd readEndTag() fail
    {
        try .closeTag(try .readTag())
    }

    private mtd closeTag(tag: string) fail
    {
        if .stackTags.isEmpty()
        {
            fail .getError("unexpected XML closing tag")
        }

        let start = .stackTags.back()
        if not Utf8.startsWith(tag, "/") or tag[1 to ] != start
        {
            fail .getError(Format.toString("invalid end tag [[%]] for [[%]]", tag, start))
        }

        discard .stackTags.popBack()
    }

    // Reads a predefined entity or XML character reference after an '&'.
    internal mtd readEntity()->rune fail
    {
        let rest = .stream.remainingString()
        if not rest.count
        {
            fail .getError("unknown XML entity")
        }

        if rest[0] != '#'
        {
            var name:  string
            var value: rune
            switch rest[0]
            {
            case 'l':
                name  = "lt;"
                value = '<'

            case 'g':
                name  = "gt;"
                value = '>'

            case 'q':
                name  = "quot;"
                value = '"'

            case 'a':
                if rest.count >= 2 and rest[1] == 'm'
                {
                    name  = "amp;"
                    value = '&'
                }
                else
                {
                    name  = "apos;"
                    value = '\''
                }

            default:
                fail .getError("unknown XML entity")
            }

            if not Utf8.startsWith(rest, name)
            {
                fail .getError("unknown XML entity")
            }

            .stream.advance(name.count)
            return value
        }

        let hex   = rest.count >= 2 and rest[1] == 'x'
        let radix = hex ? 16_u32 : 10_u32
        let first = hex ? 2_u64 : 1_u64
        var next  = first
        var value = 0_u32
        while next < rest.count and rest[next] != ';'
        {
            let c = rest[next]
            var digit: u32
            if '0' <= c and c <= '9'
            {
                digit = cast(u32, c - '0')
            }
            else if radix == 16 and 'a' <= c and c <= 'f'
            {
                digit = cast(u32, c - 'a' + 10)
            }
            else if radix == 16 and 'A' <= c and c <= 'F'
            {
                digit = cast(u32, c - 'A' + 10)
            }
            else
            {
                .stream.advance(next)
                fail .getError("malformed XML character reference")
            }

            if digit >= radix or value > (0x10FFFF - digit) / radix
            {
                .stream.advance(next)
                fail .getError("XML character reference is outside the Unicode range")
            }

            value = value * radix + digit
            next  += 1
        }

        .stream.advance(next)
        if next == rest.count
        {
            fail .getError("malformed XML character reference")
        }

        if next == first
        {
            fail .getError("empty XML character reference")
        }

        .stream.advance()     // semicolon

        // XML 1.0 Char: #x9 | #xA | #xD | [#x20-#xD7FF] |
        // [#xE000-#xFFFD] | [#x10000-#x10FFFF].
        if not (value == 0x9 or
                value == 0xA or
                value == 0xD or
                (0x20 <= value and value <= 0xD7FF) or
                (0xE000 <= value and value <= 0xFFFD) or
                (0x10000 <= value and value <= 0x10FFFF))
        {
            fail .getError("XML character reference names a character forbidden by XML 1.0")
        }

        return cast(rune, value)
    }

    internal mtd getError(val: string)->SyntaxError
    {
        var err: #returntype
        err.message = Errors.mkString(val)
        err.seek    = .stream.seek
        err.line    = 1
        err.col     = 1

        let data = .stream.data()
        for i in err.seek
        {
            if data[i] == '\n'
            {
                err.line += 1
                err.col  = 1
            }
            else
            {
                err.col += 1
            }
        }

        return err
    }

    internal mtd zapBlanks()
    {
        // XML 1.0 S contains only space, tab, line feed and carriage return. Latin1.isSpace
        // also accepts NEL and non-breaking space, which are valid text but not separators.
        let bytes = .stream.remainingBytes()
        let next  = skipAsciiBlanks(bytes.buffer, bytes.buffer + bytes.count)
        if next != bytes.buffer
        {
            .stream.advance(cast(u64, next - bytes.buffer))
        }
    }

    // Starts decoding from borrowed XML bytes and resets reusable state.
    mtd startRead(input: [..] const u8) fail
    {
        .stream = ByteStream.openRead(input)
        .stackTags.clear()
        let valid = Utf8.validPrefixLength(input)
        if valid != input.count
        {
            .stream.setPosition(valid)
            fail .getError("XML document is not valid UTF-8")
        }

        let forbidden = xmlForbiddenByteOffset(input)
        if forbidden < input.count
        {
            .stream.setPosition(forbidden)
            fail .getError("XML document contains a character forbidden by XML 1.0")
        }

        let bytes = .stream.remainingBytes()
        if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
        {
            .stream.advance(3)
        }
    }

    // Returns whether another sequence element follows, that is, whether the next non-blank byte does not start a tag.
    mtd toNextSequenceElement(_: *u64)->bool
    {
        .zapBlanks()
        return .stream.peekU8() != '<'
    }

    // Reads the tag that opens a section.
    mtd beginSection(_: SectionKind) fail
    {
        discard try .readStartTag()
    }

    // Reads and validates the matching tag that closes a section.
    mtd endSection() fail
    {
        try .readEndTag()
    }

    // Skips an optional XML declaration, then reads the tag that opens the document.
    mtd beginRoot() fail
    {
        .zapBlanks()
        let rest = .stream.remainingString()
        if Utf8.startsWith(rest, "<?")
        {
            let end = Utf8.indexOf(rest, "?>")
            if end == Swag.U64.Max
            {
                fail .getError("malformed XML declaration, missing closing [[?>]]")
            }

            .stream.advance(end + 2)
        }

        discard try .readStartTag()
    }

    // Reads the matching root close tag and rejects non-whitespace data after it.
    mtd endRoot() fail
    {
        try .readEndTag()
        .zapBlanks()
        if .stream.position() != .stream.length()
        {
            fail .getError("XML document has trailing data")
        }
    }

    // Reads the start tag of `val`. A mismatch leaves the input ready for the next field.
    mtd beginElement(val: TypeValue)->bool fail
    {
        let start = .stream.position()
        defer #fail .stream.setPosition(start)
        let tag = try .readTag()
        if tag != val.name
        {
            fail .getError("invalid property name")
        }

        .stackTags.add(tag)
        return true
    }

    // Reads the end tag of the current element.
    mtd endElement(_: TypeValue) fail
    {
        try .readEndTag()
    }

    private mtd skipActiveElement() fail
    {
        let depth = .stackTags.count
        while .stackTags.count >= depth
        {
            let next = Utf8.indexOf(.stream.remainingBytes(), "<")
            if next == Swag.U64.Max
            {
                fail .getError("XML element is missing its closing tag")
            }

            .stream.advance(next)
            let tag = try .readTag()
            if tag[0] == '/'
            {
                try .closeTag(tag)
            }
            else
            {
                .stackTags.add(tag)
            }
        }
    }

    // Completes a struct field, leaving the following field accessible after a payload error.
    #[Swag.NoDoc]
    mtd endElementPermissive(field: TypeValue) fail
    {
        let start = .stream.position()
        var failure: Swag.Error
        catch .readEndTag() into failure
        if not failure.isEmpty()
        {
            if not .stackTags.isEmpty() and .stackTags.back() == field.name
            {
                .stream.setPosition(start)
                discard catch .skipActiveElement()
            }

            try failure.raise()
        }
    }

    {
        // Returns false, so the decoder reads the fields of the struct.
        mtd beginStruct(_: typeinfo, _: *const u8)->bool fail => false

        // Does nothing: the struct ends with its last element.
        mtd endStruct() fail {}

        // Does nothing: the sequence ends before the next tag.
        mtd endSequence() fail {}

        // Does nothing: an XML value needs no opening mark.
        mtd beginValue() fail {}

        // Does nothing: an XML value needs no closing mark.
        mtd endValue() fail {}
    }

    // Reads a decimal prefix in bulk. The scalar path handles all other accepted spellings.
    private mtd readDecimalSequence!{NT}(values: *Array!{NT}, length: u64)
    {
        const Signed      = NT == s8 or NT == s16 or NT == s32 or NT == s64
        const Bits        = #sizeof(NT) * 8
        const PositiveMax = Swag.U64.Max >> (64 - Bits + (Signed ? 1 : 0))
        const NegativeMax = Signed ? 1_u64 << (Bits - 1) : 0_u64
        let start = .stream.remainingBytes().buffer
        let end   = start + length
        var next  = skipAsciiBlanks(start, end)
        while next < end
        {
            let token  = scanDecimalInteger(next, end, PositiveMax, NegativeMax, false)
            let suffix = token.end
            if not suffix or (suffix < end and not isAsciiBlank(deref suffix))
            {
                break
            }

            #static if Signed
            {
                values.add(cast(NT, signedDecimalValue(token.value, token.negative)))
            }
            else
            {
                values.add(cast(NT, token.value))
            }

            next = skipAsciiBlanks(suffix, end)
        }

        .stream.advance(cast(u64, next - start))
    }

    private mtd readBooleanSequence(values: *Array!{bool}, length: u64) fail
    {
        let origin = .stream.position()
        let start  = .stream.remainingBytes().buffer
        let end    = start + length
        var next   = skipAsciiBlanks(start, end)
        while next < end
        {
            let width = StrConv.booleanLiteralWidth(next, end, legacy: true)

            let suffix = next + width
            if width and (suffix == end or isAsciiBlank(deref suffix))
            {
                values.add(width == 4 or (width == 1 and deref next == '1'))
                next = suffix
            }
            else
            {
                // The scalar parser retains the legacy spellings and exact malformed-token errors.
                .stream.setPosition(origin + cast(u64, next - start))
                values.add(try .readNative!{bool}())
                next = start + (.stream.position() - origin)
            }

            next = skipAsciiBlanks(next, end)
        }

        .stream.setPosition(origin + length)
    }

    private mtd readFloatingSequence!{NT}(values: *Array!{NT}, length: u64) fail
    {
        let origin = .stream.position()
        let start  = .stream.remainingBytes().buffer
        let end    = start + length
        var next   = skipAsciiBlanks(start, end)
        while next < end
        {
            let token  = scanDecimalFloat(next, end)
            let suffix = token.end
            if not suffix or (suffix < end and not isAsciiBlank(deref suffix))
            {
                // Preserve the scalar parser's additional spellings and its error position.
                .stream.setPosition(origin + cast(u64, next - start))
                values.add(try .readFloatingValue!{NT}())
                next = start + (.stream.position() - origin)
            }
            else
            {
                #static if NT == f32
                {
                    let size   = cast(u32, suffix - next)
                    let source = Swag.makeSlice(next, cast(u64, size))
                    if Math.abs(token.value) > Swag.F32.Max
                    {
                        .stream.setPosition(origin + cast(u64, next - start))
                        values.add(try .roundFloatingValue(token.value, source, size))
                    }
                    else
                    {
                        values.add(try StrConv.Atod.roundF32(token.value, source, size, {}))
                    }
                }
                else
                {
                    values.add(token.value)
                }

                next = suffix
            }

            next = skipAsciiBlanks(next, end)
        }

        .stream.setPosition(origin + length)
    }

    private mtd readFixedNativeSequence!{NT}(data: *u8, count: u64) fail
    {
        if not count
        {
            return
        }

        // Every native value consumes at least one byte. Bound the scratch space even on short input.
        const InlineCount = 32
        let capacity = Math.min(count, .stream.remainingBytes().count)
        let size     = capacity * #sizeof(NT)
        var local: [InlineCount] NT
        var heap:  maybe [*] void
        var staged   = cast([*] NT, ref local[0])
        if capacity > InlineCount
        {
            heap   = Memory.alloc(size, alignment: #alignof(NT))
            staged = cast([*] NT, unwrap heap)
        }

        defer if heap
        {
            Memory.free(heap, size)
        }

        for index in capacity
        {
            staged[index] = try .readNative!{NT}()
        }

        if capacity != count
        {
            fail .getError("XML sequence has fewer values than its destination")
        }

        Memory.copy(data, staged, size)
    }

    private mtd readNativeSequence!{NT}(data: *u8, count: *u64, dynamic: bool) fail
    {
        if not dynamic
        {
            // Fixed arrays can share their enclosing element with adjacent arrays or raw values.
            try .readFixedNativeSequence!{NT}(data, deref count)
            return
        }

        let start  = .stream.position()
        let offset = Utf8.indexOf(.stream.remainingBytes(), "<")
        if offset == Swag.U64.Max
        {
            .stream.setPosition(.stream.length())
            fail .getError("XML sequence is missing its closing tag")
        }

        let closing = start + offset
        .stream.setPosition(closing)
        let tag = try .readTag()
        if not tag.count or tag[0] != '/' or tag[1 to ] != .stackTags.back()
        {
            fail .getError("XML sequence has a mismatched closing tag")
        }

        .stream.setPosition(start)
        defer #fail .stream.setPosition(closing)
        let destination = cast(*Array!{NT}, data)
        var values: Array!{NT}
        values.allocator = destination.allocator
        values.reserve(Math.min(destination.count, offset / 2 + 1))
        #static if NT == bool
        {
            try .readBooleanSequence(ref values, offset)
        }
        else if Reflection.isFloat(NT)
        {
            try .readFloatingSequence(ref values, offset)
        }
        else
        {
            #static if Reflection.isInteger(NT)
            {
                .readDecimalSequence(ref values, offset)
            }

            while .toNextSequenceElement(count)
            {
                values.add(try .readNative!{NT}())
            }
        }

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

    // Begins a sequence and returns whether it read a complete native array.
    mtd beginSequence(type: maybe typeinfo, data: maybe *u8, count: *u64)->bool fail
    {
        let dynamicType = Reflection.dynamicArrayElementType(type)
        let elementType = dynamicType orelse type
        if not elementType or not data or .stackTags.isEmpty()
        {
            return false
        }

        let resolved = Reflection.resolveAliases(elementType)
        if not Reflection.isNative(resolved)
        {
            return false
        }

        let nativeType = assume cast(*const TypeInfoNative, resolved)
        let dynamic    = dynamicType != null
        switch nativeType.nativeKind
        {
        case .Bool:       try .readNativeSequence!{bool}(data, count, dynamic)
        case .S8:         try .readNativeSequence!{s8}(data, count, dynamic)
        case .S16:        try .readNativeSequence!{s16}(data, count, dynamic)
        case .S32:        try .readNativeSequence!{s32}(data, count, dynamic)
        case .S64:        try .readNativeSequence!{s64}(data, count, dynamic)
        case .U8:         try .readNativeSequence!{u8}(data, count, dynamic)
        case .U16:        try .readNativeSequence!{u16}(data, count, dynamic)
        case .U32, .Rune: try .readNativeSequence!{u32}(data, count, dynamic)
        case .U64:        try .readNativeSequence!{u64}(data, count, dynamic)
        case .F32:        try .readNativeSequence!{f32}(data, count, dynamic)
        case .F64:        try .readNativeSequence!{f64}(data, count, dynamic)
        default:          return false
        }

        return true
    }

    #[Swag.Inline]
    private func isValueDelimiter(next, end: [*] const u8)->bool
        => next == end or deref next == '<' or isAsciiBlank(deref next)

    #[Swag.Inline]
    private func scanSignedDecimal(start, end: [*] const u8)->DecimalIntegerSpan
    {
        let negative = start < end and deref start == '-'
        let digits   = negative ? start + 1 : start
        var next     = digits
        var value    = 0_u64
        for 3
        {
            if next == end or not Latin1.isDigit(deref next)
            {
                break
            }

            value = value * 10 + deref next - '0'_u8
            next  += 1
        }

        if next == digits
        {
            return {}
        }

        if isValueDelimiter(next, end)
        {
            return {end: next, value, negative}
        }

        if not Latin1.isDigit(deref next)
        {
            return {}
        }

        let parsed = scanDecimalInteger(start, end, cast(u64, Swag.S64.Max), 1_u64 << 63, false)
        return parsed.end and isValueDelimiter(parsed.end, end) ? parsed : {}
    }

    // Implementation entry point for the published generic native reader.
    #[Swag.NoDoc]
    mtd readSignedInteger(minimum, maximum: s64)->s64 fail
    {
        .zapBlanks()
        let bytes   = .stream.remainingBytes()
        let end     = bytes.buffer + bytes.count
        let decimal = scanSignedDecimal(bytes.buffer, end)
        let suffix  = decimal.end
        if suffix
        {
            let value = signedDecimalValue(decimal.value, decimal.negative)
            if value >= minimum and value <= maximum
            {
                .stream.advance(cast(u64, suffix - bytes.buffer))
                return value
            }
        }

        let parsed = try StrConv.parseS64ForXml(.stream.remainingString())
        if parsed.ovf or parsed.value < minimum or parsed.value > maximum
        {
            fail .getError("XML number is outside the range of its type")
        }

        .stream.advance(parsed.eat)
        return parsed.value
    }

    // Implementation entry point for the published generic native reader.
    #[Swag.NoDoc]
    mtd roundFloatingValue(value: f64, source: [..] const u8, length: u32)->f32 fail
    {
        var overflow: bool
        let rounded = try StrConv.Atod.roundF32WithOverflow(value, source, length, ref overflow)
        if overflow
        {
            fail .getError("XML number is outside the range of its type")
        }

        return rounded
    }

    private mtd readFloatingValue!{NT}()->NT fail
    {
        .zapBlanks()
        let bytes   = .stream.remainingBytes()
        let end     = bytes.buffer + bytes.count
        let decimal = scanDecimalFloat(bytes.buffer, end)
        let suffix  = decimal.end
        if suffix and (suffix == end or deref suffix == '<' or isAsciiBlank(deref suffix))
        {
            let length = cast(u32, suffix - bytes.buffer)
            var value: NT
            #static if NT == f32
            {
                if Math.abs(decimal.value) > Swag.F32.Max
                {
                    value = try .roundFloatingValue(decimal.value, bytes, length)
                }
                else
                {
                    value = try StrConv.Atod.roundF32(decimal.value, bytes, length, {})
                }
            }
            else
            {
                value = decimal.value
            }

            .stream.advance(length)
            return value
        }

        var length = 0_u64
        while length < bytes.count
        {
            let byte = bytes[length]
            if byte == '<' or byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r'
            {
                break
            }

            length += 1
        }

        let parsed = try StrConv.parseF64Invariant(Swag.makeString(bytes.buffer, length))
        if parsed.ovf
        {
            fail .getError("XML number is outside the range of its type")
        }

        var value: NT
        #static if NT == f32
        {
            value = try .roundFloatingValue(parsed.value, bytes, parsed.eat)
        }
        else
        {
            value = parsed.value
        }

        .stream.advance(parsed.eat)
        return value
    }

    #[Swag.NoDoc]
    mtd readF32Value()->f32 fail => try .readFloatingValue!{f32}()

    #[Swag.NoDoc]
    mtd readF64Value()->f64 fail => try .readFloatingValue!{f64}()

    // Reads a native value at the current XML position.
    mtd readNative!{NT}()->NT fail
    {
        #static switch NT
        {
        case bool:
            .zapBlanks()
            let val = try StrConv.parseBool(.stream.remainingString())
            .stream.advance(val.eat)
            return val.value

        case Core.String:
            var result: #returntype
            let origin = .stream.position()
            let bytes  = .stream.remainingBytes()
            var next   = 0_u64
            while next < bytes.count
            {
                let special = Math.min(bytes.count, Utf8.indexOfAny(bytes, "<&\r]", next))
                result.append(Swag.makeString(bytes.buffer + next, special - next))
                next = special
                if next == bytes.count or bytes[next] == '<'
                {
                    break
                }

                let c = bytes[next]
                if c == ']' and bytes.count - next >= 3
                {
                    if bytes[next + 1] == ']' and bytes[next + 2] == '>'
                    {
                        .stream.setPosition(origin + next)
                        fail .getError("XML text contains the forbidden CDATA terminator")
                    }
                }

                next += 1
                if c == '\r'
                {
                    // XML normalizes CR and CRLF line endings to LF before parsing text.
                    result += '\n'
                    if next < bytes.count and bytes[next] == '\n'
                    {
                        next += 1
                    }
                }
                else if c == '&'
                {
                    .stream.setPosition(origin + next)
                    let decoded = try .readEntity()
                    next = .stream.position() - origin
                    if decoded < 0x80
                    {
                        result.append(cast(u8, decoded))
                    }
                    else
                    {
                        result.append(decoded)
                    }
                }
                else
                {
                    result += c
                }
            }

            .stream.setPosition(origin + next)
            return result

        case f32:
            return try .readF32Value()

        case f64:
            return try .readF64Value()

        case s8:
            return cast(s8, (try .readSignedInteger(Swag.S8.Min, Swag.S8.Max)))

        case s16:
            return cast(s16, (try .readSignedInteger(Swag.S16.Min, Swag.S16.Max)))

        case s32:
            return cast(s32, (try .readSignedInteger(Swag.S32.Min, Swag.S32.Max)))

        case s64:
            return try .readSignedInteger(Swag.S64.Min, Swag.S64.Max)

        default:
            .zapBlanks()
            var parsed: {value: NT, eat: u32, ovf: bool}
            #static switch NT
            {
            case u8:  parsed = try StrConv.parseU8(.stream.remainingString())
            case u16: parsed = try StrConv.parseU16(.stream.remainingString())
            case u32: parsed = try StrConv.parseU32(.stream.remainingString())
            case u64: parsed = try StrConv.parseU64(.stream.remainingString())
            default:  #error("invalid type")
            }

            if parsed.ovf
            {
                fail .getError("XML number is outside the range of its type")
            }

            .stream.advance(parsed.eat)
            return parsed.value
        }
    }
}
