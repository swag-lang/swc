#global namespace Serialization
#global namespace Write
#global public

using Swag, Core.Errors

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
        late output:    *ConcatBuffer                // Output buffer for generated JSON.
        indent:         u32                          // Current indentation level.
        containerDepth: u32                          // Current logical nesting depth for arrays/objects.
        fmtInt:         StrConv.ConvertFormatInt     // Format used for converting integers.
        fmtFloat:       StrConv.ConvertFormatFloat = {fmt: 'g'_u8}     // Format used for converting floating-point numbers.
        lastSeekValue:  ConcatBufferPosition         // Position used for rollback of trailing commas.
        invalidUtf8:    bool                         // Whether a string held invalid UTF-8 bytes.
    }
}

impl Json
{
    // Returns true, because JSON is a textual format.
    mtd isTextual()->bool => true

    // Returns the identity written for a type value: the canonical runtime crc.
    mtd typeCrcOf(type: typeinfo?)->u32
    {
        if not type
        {
            return 0
        }

        return type.crc
    }

    internal mtd writeIndent()
    {
        if not .options.saveBlanks
        {
            return
        }

        for .indent * .options.indentLevel
        {
            .output.addNative(' '_u8)
        }
    }

    internal mtd writeString(value: string?)
    {
        const Hex = "0123456789ABCDEF"

        .output.addNative('"'_u8)
        if value
        {
            var bytes = cast(const [..] u8, value)
            if not Utf8.isValid(bytes)
            {
                .invalidUtf8 = true
            }

            while bytes.count
            {
                let plain = jsonPlainByteCount(bytes)
                if plain
                {
                    .output.addBytes(bytes[until plain], contiguous: false)
                }

                if plain == bytes.count
                {
                    break
                }

                let c = bytes[plain]
                switch c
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
                    .output.addNative(Hex[c >> 4])
                    .output.addNative(Hex[c & 0x0F])
                }

                bytes = bytes[plain + 1 until bytes.count]
            }
        }

        .output.addNative('"'_u8)
    }

    // Starts writing a document to `buf`.
    mtd startWrite(buf: *ConcatBuffer)
    {
        .output         = buf
        .indent         = 0
        .containerDepth = 0
        .lastSeekValue  = {}
        .invalidUtf8    = false
    }

    // Does nothing: a JSON document needs no root mark.
    mtd beginRoot() {}

    // Does nothing: a JSON document needs no root mark.
    mtd endRoot() fail
    {
        if .invalidUtf8
        {
            fail SerializationError{"JSON output contains invalid UTF-8"}
        }
    }

    // Begins a JSON array.
    mtd beginSequence(_: typeinfo?, _: const *void?, _: u64)->bool
    {
        .output.addBytes("[")
        .lastSeekValue  = .output.position()
        .containerDepth += 1
        if .options.saveBlanks
        {
            .output.addBytes("\n")
            .indent += 1
            .writeIndent()
        }

        return false
    }

    // Ends a JSON array.
    mtd endSequence()
    {
        .output.truncate(.lastSeekValue)
        if .options.saveBlanks
        {
            .output.addBytes("\n")
            .indent -= 1
            .writeIndent()
        }

        .containerDepth -= 1
        .output.addBytes("]")
        .lastSeekValue = .output.position()
    }

    // Begins a JSON object section.
    mtd beginSection(_: SectionKind)
    {
        .output.addBytes("{")
        .lastSeekValue  = .output.position()
        .containerDepth += 1
        if .options.saveBlanks
        {
            .output.addBytes("\n")
            .indent += 1
            .writeIndent()
        }
    }

    // Ends a JSON object section.
    mtd endSection()
    {
        .output.truncate(.lastSeekValue)
        if .options.saveBlanks
        {
            .output.addBytes("\n")
            .indent -= 1
            .writeIndent()
        }

        .containerDepth -= 1
        .output.addBytes("}")
        .lastSeekValue = .output.position()
    }

    // Opens a struct as a JSON object and returns false, so the encoder writes its fields.
    mtd beginStruct(_: typeinfo?, _: const *u8?)->bool
    {
        .beginSection(.Ordered)
        return false
    }

    // Closes the JSON object of the current struct.
    mtd endStruct()
    {
        .endSection()
    }

    // Writes the key of the property `val`.
    mtd beginElement(val: TypeValue)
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

    // Writes a Boolean, a number, or a string as a JSON value.
    mtd(NT) writeNative(value: NT)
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
            StrConv.convertInt(.output, value, .fmtInt)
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
