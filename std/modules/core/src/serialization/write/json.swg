#global namespace Serialization
#global namespace Write
#global public

using Swag, Core.Errors, Core.Math

// Options for customizing JSON formatting.
struct JsonOptions
{
    public
    {
        indentLevel: u32 = 4     // Number of spaces per indentation level.
        saveBlanks:  bool        // Whether to include indentation and line breaks.
    }
}

// Writes declaration-driven JSON.
//
// Non-finite floating-point values have no JSON representation and are written as
// `null`. Strings escape every JSON control character and preserve valid UTF-8.
// Invalid UTF-8 fails with [[Core.Errors.SerializationError]] when the document ends.
struct Json
{
    public options: JsonOptions     // Formatting options.

    internal
    {
        late output:    *ConcatBuffer            // Output buffer for generated JSON.
        indent:         u32                      // Current indentation level.
        containerDepth: u32                      // Current logical nesting depth for arrays/objects.
        fmtFloat:       StrConv.ConvertFormatFloat = {fmt: 'g'_u8}     // Format used for converting floating-point numbers.
        lastSeekValue:  ConcatBufferPosition     // Position used for rollback of trailing commas.
        invalidUtf8:    bool                     // Whether a string held invalid UTF-8 bytes.
    }
}

impl Json
{
    // Returns true, because JSON is a textual format.
    mtd isTextual()->bool => true

    // Returns the identity written for a type value: the canonical runtime crc.
    mtd typeCrcOf(type: maybe typeinfo)->u32 => type ? type.crc : 0

    internal mtd writeIndent()
        where ends .output.firstBucket
    {
        if not .options.saveBlanks
        {
            return
        }

        const Spaces = "                                                                "
        let blanks = cast([..] const u8, Spaces)
        var left   = cast(u64, .indent) * .options.indentLevel
        while left
        {
            let count = Math.min(left, blanks.count)
            .output.addBytes(blanks[until count], contiguous: false)
            left -= count
        }
    }

    private mtd writeEscape(byte: u8)
    {
        const Hex = "0123456789ABCDEF"
        switch byte
        {
        case '"':
            .output.addBytes("\\\"")

        case '\\':
            .output.addBytes("\\\\")

        case '\b':
            .output.addBytes("\\b")

        case '\f':
            .output.addBytes("\\f")

        case '\n':
            .output.addBytes("\\n")

        case '\r':
            .output.addBytes("\\r")

        case '\t':
            .output.addBytes("\\t")

        default:
            .output.addBytes("\\u00")
            .output.addNative(Hex[byte >> 4])
            .output.addNative(Hex[byte & 0x0F])
        }
    }

    internal mtd writeString(value: maybe string)
        where ends .output.firstBucket
    {
        .output.addNative('"'_u8)
        if value
        {
            let bytes = cast([..] const u8, value)
            if not Utf8.isValid(bytes)
            {
                .invalidUtf8 = true
            }

            const VectorSize = #sizeof(Simd.U8x16)
            var start, offset: u64
            while bytes.count - offset >= VectorSize
            {
                let block   = Simd.load(bytes.buffer + offset)
                var special = jsonEscapeMask(block)
                while special
                {
                    let index = offset + Math.trailingZeros(special)
                    if start < index
                    {
                        .output.addBytes(bytes[start until index], contiguous: false)
                    }

                    .writeEscape(bytes[index])
                    start   = index + 1
                    special &= special - 1
                }

                offset += VectorSize
            }

            while offset < bytes.count
            {
                if jsonNeedsEscape(bytes[offset])
                {
                    .output.addBytes(bytes[start until offset], contiguous: false)
                    .writeEscape(bytes[offset])
                    start = offset + 1
                }

                offset += 1
            }

            .output.addBytes(bytes[start until bytes.count], contiguous: false)
        }

        .output.addNative('"'_u8)
    }

    // Starts writing a document to `buf`.
    mtd startWrite(buf: *ConcatBuffer)
        where .output keeps buf
    {
        .output         = buf
        .indent         = 0
        .containerDepth = 0
        .lastSeekValue  = {}
        .invalidUtf8    = false
    }

    // Does nothing: a JSON document needs no root mark.
    mtd beginRoot() {}

    // Reports the invalid UTF-8 met while writing.
    mtd endRoot() fail
    {
        if .invalidUtf8
        {
            fail SerializationError{"JSON output contains invalid UTF-8"}
        }
    }

    private mtd writeLiteralSequence!{NT}(data: [*] const NT, count: u64, separator: [..] const u8)
    {
        // The compact form keeps the cheaper one-byte separator.
        if separator.count == 1
        {
            appendPrimitiveSequence(.output, data, count, ','_u8)
        }
        else
        {
            appendPrimitiveSequence(.output, data, count, separator)
        }
    }

    private mtd writeFloatSequence!{NT}(data: [*] const NT, count: u64, separator: [..] const u8)
    {
        for index in count
        {
            if index
            {
                .output.addBytes(separator, contiguous: false)
            }

            .writeNative(data[index])
        }
    }

    private mtd tryWritePrimitiveSequence(type: maybe typeinfo, data: *const void, count: u64, separator: [..] const u8)->bool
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
        var source     = cast([*] const u8, data)
        if dynamicType and count
        {
            source = unwrap (cast(*const Array!{u8}, data)).buffer
        }

        switch nativeType.nativeKind
        {
        case .Bool: .writeLiteralSequence(cast([*] const bool, source), count, separator)
        case .S8:   .writeLiteralSequence(cast([*] const s8, source), count, separator)
        case .S16:  .writeLiteralSequence(cast([*] const s16, source), count, separator)
        case .S32:  .writeLiteralSequence(cast([*] const s32, source), count, separator)
        case .S64:  .writeLiteralSequence(cast([*] const s64, source), count, separator)
        case .U8:   .writeLiteralSequence(source, count, separator)
        case .U16:  .writeLiteralSequence(cast([*] const u16, source), count, separator)
        case .U32:  .writeLiteralSequence(cast([*] const u32, source), count, separator)
        case .U64:  .writeLiteralSequence(cast([*] const u64, source), count, separator)
        case .F32:  .writeFloatSequence(cast([*] const f32, source), count, separator)
        case .F64:  .writeFloatSequence(cast([*] const f64, source), count, separator)
        default:    return false
        }

        return true
    }

    // Opens a JSON array or object.
    private mtd openContainer(opening: string)
    {
        .output.addBytes(opening)
        .lastSeekValue  = .output.position()
        .containerDepth += 1
        if .options.saveBlanks
        {
            .output.addBytes("\n")
            .indent += 1
            .writeIndent()
        }
    }

    // Closes a JSON array or object, dropping the separator after its last value.
    private mtd closeContainer(closing: string)
    {
        .output.truncate(.lastSeekValue)
        if .options.saveBlanks
        {
            .output.addBytes("\n")
            .indent -= 1
            .writeIndent()
        }

        .containerDepth -= 1
        .output.addBytes(closing)
        .lastSeekValue = .output.position()
    }

    // Begins a JSON array and writes its values at once when they are native.
    mtd beginSequence(type: maybe typeinfo, data: maybe *const void, count: u64)->bool
        where ends .output.firstBucket
    {
        .openContainer("[")
        if not data
        {
            return false
        }

        const MaxBatchedIndent = 128
        let columns = .options.saveBlanks ? cast(u64, .indent) * .options.indentLevel : 0
        if columns > MaxBatchedIndent
        {
            return false
        }

        var separator: [MaxBatchedIndent + 2] u8
        separator[0] = ','
        separator[1] = '\n'
        Memory.set(cast([*] u8, ref separator[0]) + 2, ' ', columns)
        let width   = .options.saveBlanks ? columns + 2 : 1
        let handled = .tryWritePrimitiveSequence(type, data, count, separator[until width])
        if handled and count
        {
            .lastSeekValue = .output.position()
        }

        return handled
    }

    // Ends a JSON array.
    mtd endSequence()
        where ends .output.firstBucket
    {
        .closeContainer("]")
    }

    // Begins a JSON object section.
    mtd beginSection(_: SectionKind)
        where ends .output.firstBucket
    {
        .openContainer("{")
    }

    // Ends a JSON object section.
    mtd endSection()
        where ends .output.firstBucket
    {
        .closeContainer("}")
    }

    // Opens a struct as a JSON object and returns false, so the encoder writes its fields.
    mtd beginStruct(_: maybe typeinfo, _: maybe *const u8)->bool
        where ends .output.firstBucket
    {
        .beginSection(.Ordered)
        return false
    }

    // Closes the JSON object of the current struct.
    mtd endStruct()
        where ends .output.firstBucket
    {
        .endSection()
    }

    // Writes the key of the property `val`.
    mtd beginElement(val: TypeValue)
        where ends .output.firstBucket
    {
        .writeString(wireFieldKey(val))
        .output.addNative(':'_u8)
        if .options.saveBlanks
        {
            .output.addBytes(" ")
        }
    }

    // Does nothing: a property ends with its value.
    mtd endElement(_: TypeValue) {}

    // Does nothing: a JSON value needs no opening mark.
    mtd beginValue() {}

    // Appends the separator that follows a value inside an array or an object.
    mtd endValue()
        where ends .output.firstBucket
    {
        if .containerDepth == 0
        {
            return
        }

        .lastSeekValue = .output.position()
        .output.addBytes(",")
        if .options.saveBlanks
        {
            .output.addBytes("\n")
        }

        .writeIndent()
    }

    private mtd writeInteger(value: s64) => appendDecimal(.output, value)

    private mtd writeInteger(value: u64) => appendDecimal(.output, value)

    // Writes a Boolean, a number, or a string as a JSON value.
    mtd writeNative!{NT}(value: NT)
        where ends .output.firstBucket
    {
        #static if NT == bool
        {
            .output.addBytes(value ? "true" : "false")
        }
        else if Reflection.isFloat(NT)
        {
            if Math.isFinite(value)
            {
                StrConv.convertFloatInvariant(.output, value, .fmtFloat)
            }
            else
            {
                .output.addBytes("null")
            }
        }
        else if Reflection.isInteger(NT)
        {
            #static if NT == s8 or NT == s16 or NT == s32 or NT == s64
            {
                .writeInteger(cast(s64, value))
            }
            else
            {
                .writeInteger(cast(u64, value))
            }
        }
        else if Reflection.isString(NT)
        {
            .writeString(value)
        }
        else
        {
            #error("invalid type")
        }
    }
}
