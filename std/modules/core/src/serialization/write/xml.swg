#global #[Swag.StrictSafety]
#global namespace Serialization
#global namespace Write
#global public

using Swag, Core.Errors, Core.Math

// Returns whether the reader consumes `type` as one undelimited text value.
internal func xmlIsStringValue(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    let resolved = Reflection.enumUnderlyingType(Reflection.resolveAliases(type))
    return Reflection.isString(resolved) or resolved == Core.String
}

// Returns whether the XML reader can consume values of `type` in its ordered element format.
internal func xmlCanWrite(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    var resolved = Reflection.resolveAliases(type)
    if Reflection.isEnum(resolved)
    {
        let underlying = Reflection.enumUnderlyingType(resolved)
        return Reflection.isString(underlying) or xmlCanWrite(underlying)
    }

    if Reflection.isNative(resolved)
    {
        return Reflection.isBool(resolved) or
               Reflection.isInteger(resolved) or
               Reflection.isFloat(resolved) or
               Reflection.isRune(resolved)
    }

    if resolved == Core.String or Reflection.isType(resolved)
    {
        return true
    }

    if Reflection.isInterface(resolved)
    {
        return false
    }

    let elementType = Reflection.dynamicArrayElementType(resolved)
    if elementType
    {
        // The reader has no end marker for dynamic arrays of structs.
        return not Reflection.isStruct(elementType) and xmlCanWriteItems(elementType)
    }

    if Reflection.isStaticArray(resolved)
    {
        let arrayType = assume cast(*const TypeInfoArray, resolved)
        return xmlCanWriteItems(arrayType.pointedType)
    }

    if not Reflection.isStruct(resolved) or Reflection.isTuple(resolved)
    {
        return false
    }

    if Reflection.hasInterface(resolved, ISerialize)
    {
        return true
    }

    let typeStruct = assume cast(*const TypeInfoStruct, resolved)
    for ref field in typeStruct.fields where not isExcludedField(field)
    {
        if not xmlCanWrite(field.pointedType())
        {
            return false
        }
    }

    return true
}

// Returns whether the values of an array can follow one another as text. A string would run into the
// next one, and a dynamic array has no end marker.
private func xmlCanWriteItems(elementType: typeinfo)->bool
{
    return not xmlIsStringValue(elementType) and
           not Reflection.dynamicArrayElementType(elementType) and
           xmlCanWrite(elementType)
}

// Stages a complete tag before writing it. A common short name fits on the stack.
private struct XmlTag
{
    inlineBytes: [64] u8
    extraBytes:  Array!{u8}
    length:      u64
}

private impl XmlTag
{
    func encode(name: string, closing: bool)->XmlTag
    {
        var result: #returntype
        let prefix    = closing ? 2_u64 : 1_u64
        let end       = prefix + name.count
        result.length = end + 1
        var bytes: [..] u8
        if result.length <= result.inlineBytes.count
        {
            bytes = result.inlineBytes[until result.length]
        }
        else
        {
            result.extraBytes.resize(result.length)
            bytes = result.extraBytes.toSlice()
        }

        bytes[0] = '<'
        if closing
        {
            bytes[1] = '/'
        }

        Slice.copy(bytes[prefix until end], cast([..] const u8, name))
        bytes[end] = '>'
        return result
    }

    mtd const toSlice()->[..] const u8
        where result from me
    {
        return .length <= .inlineBytes.count ? .inlineBytes[until .length] : .extraBytes.toSlice()
    }
}

// Writes XML whose element order matches the serialized Swag type.
//
// The document root is named `root`, each struct field becomes an element named after its
// source field, and Boolean or numeric sequences store values separated by spaces. Integer
// signs are ASCII. Non-finite floats use `+Inf`, `-Inf` and `NaN`. [[Core.String]]
// values escape the five predefined XML entities, and carriage returns use a character
// reference so XML line-ending normalization preserves them. Unsupported value shapes fail
// with [[Core.Errors.UnsupportedFormatError]]; XML 1.0 forbidden characters fail with
// [[Core.Errors.SerializationError]] when the document ends.
struct Xml
{
    internal
    {
        #[Swag.View]
        output:               maybe *ConcatBuffer
        sequenceCounts:       Array!{u64}
        sequenceStructDepths: Array!{u64}
        structDepth:          u64
        invalidCharacters:    bool
        invalidElementName:   bool
        unsupportedValues:    bool
        fmtFloat:             StrConv.ConvertFormatFloat = {fmt: 'g'_u8}
    }
}

impl Xml
{
    internal mtd getOutput()->*ConcatBuffer
        where result from .output => unwrap .output

    // Returns true, because XML is a textual format.
    mtd isTextual()->bool => true

    // Returns the runtime CRC written when a value contains type information.
    mtd typeCrcOf(type: maybe typeinfo)->u32 => type ? type.crc : 0

    #[Swag.NoDoc]
    mtd setRootType(type: typeinfo) fail
    {
        if not xmlCanWrite(type)
        {
            fail UnsupportedFormatError{"XML does not support the serialized root type"}
        }
    }

    private func escapeEntity(byte: u8)->maybe string
    {
        switch byte
        {
        case '&':  return "&amp;"
        case '<':  return "&lt;"
        case '>':  return "&gt;"
        case '"':  return "&quot;"
        case '\'': return "&apos;"
        case '\r': return "&#13;"
        default:   return null
        }
    }

    internal mtd writeString(value: maybe string)
        where ends .output.firstBucket
    {
        if not value
        {
            return
        }

        let bytes = cast([..] const u8, value)
        if not Utf8.isValid(bytes) or xmlForbiddenByteOffset(bytes) != bytes.count
        {
            .invalidCharacters = true
        }

        const VectorSize = #sizeof(Simd.U8x16)
        let output = .getOutput()
        var start, offset: u64
        while bytes.count - offset >= VectorSize
        {
            let block   = Slice.loadAt!{Simd.U8x16}(bytes, offset)
            var special = Simd.bitmask((block == Simd.splat('&'_u8)) | (block == Simd.splat('<'_u8)) |
                                       (block == Simd.splat('>'_u8)) | (block == Simd.splat('"'_u8)) |
                                       (block == Simd.splat('\''_u8)) | (block == Simd.splat('\r'_u8)))
            while special
            {
                let index = offset + Math.trailingZeros(special)
                if start < index
                {
                    output.addBytes(bytes[start until index], contiguous: false)
                }

                output.addBytes(escapeEntity(bytes[index]))
                start   = index + 1
                special &= special - 1
            }

            offset += VectorSize
        }

        while offset < bytes.count
        {
            let entity = escapeEntity(bytes[offset])
            if entity
            {
                output.addBytes(bytes[start until offset], contiguous: false)
                output.addBytes(entity)
                start = offset + 1
            }

            offset += 1
        }

        output.addBytes(bytes[start until bytes.count], contiguous: false)
    }

    // Starts writing a document to `buf`.
    mtd startWrite(buf: *ConcatBuffer)
        where .output keeps buf
        where ends .sequenceCounts
        where ends .sequenceStructDepths
    {
        .output = buf
        .sequenceCounts.clear()
        .sequenceStructDepths.clear()
        .structDepth        = 0
        .invalidCharacters  = false
        .invalidElementName = false
        .unsupportedValues  = false
    }

    #[Swag.NoDoc]
    mtd abortWrite()
    {
        .output = null
    }

    // Writes the fixed root element around the serialized value.
    mtd beginRoot()
        where ends .output.firstBucket
    {
        .getOutput().addBytes("<root>")
    }

    // Closes the root element and reports unsupported shapes or characters forbidden by XML 1.0.
    mtd endRoot() fail
        where ends .output.firstBucket
    {
        defer .output = null
        .getOutput().addBytes("</root>")
        if .unsupportedValues
        {
            fail UnsupportedFormatError{"XML does not support the serialized value shape"}
        }

        if .invalidElementName
        {
            fail SerializationError{"XML output contains an invalid element name"}
        }

        if .invalidCharacters
        {
            fail SerializationError{"XML output contains a character forbidden by XML 1.0"}
        }
    }

    // Opens the element named by the serialized field.
    mtd beginElement(val: TypeValue)
        where ends .output.firstBucket
    {
        if not xmlCanWrite(val.pointedType)
        {
            .unsupportedValues = true
        }

        let name = val.name orelse ""
        if not xmlIsName(name)
        {
            .invalidElementName = true
        }

        let tag = XmlTag.encode(name, closing: false)
        .getOutput().addBytes(tag.toSlice(), contiguous: false)
    }

    // Closes the element named by the serialized field.
    mtd endElement(val: TypeValue)
        where ends .output.firstBucket
    {
        let tag = XmlTag.encode(val.name orelse "", closing: true)
        .getOutput().addBytes(tag.toSlice(), contiguous: false)
    }

    // Returns false, so the encoder writes the struct fields in declaration order.
    mtd beginStruct(type: maybe typeinfo, _: maybe *const u8)->bool
    {
        if not xmlCanWrite(type)
        {
            .unsupportedValues = true
        }

        .structDepth += 1
        return false
    }

    // Closes the current struct depth used to frame scalar sequences.
    mtd endStruct()
    {
        .structDepth -= 1
    }

    internal mtd writeNativeSequence!{NT}(values: [..] const NT)
        where ends .output.firstBucket
    {
        #static if Reflection.isInteger(NT) or NT == bool
        {
            let written = .sequenceCounts.backPtr()
            if deref written
            {
                .getOutput().addNative(' '_u8)
            }

            appendPrimitiveSequence(.getOutput(), values, ' '_u8)
            deref written += values.count
        }
        else
        {
            for value in values
            {
                .writeNative(value)
            }
        }
    }

    // Opens a sequence of `count` elements of the type `elementType`.
    internal mtd enterSequence(elementType: maybe typeinfo, dynamic: bool, count: u64)
        where ends .sequenceCounts
        where ends .sequenceStructDepths
    {
        if not xmlCanWrite(elementType) or
           xmlIsStringValue(elementType) or
           (dynamic and Reflection.isStruct(elementType) and count > 0) or
           (dynamic and Reflection.dynamicArrayElementType(elementType) and count > 0)
        {
            .unsupportedValues = true
        }

        // Nested arrays at the same struct depth share one flat sequence of values.
        let nested = not .sequenceCounts.isEmpty() and .sequenceStructDepths.back() == .structDepth
        .sequenceCounts.add(nested ? .sequenceCounts.back() : 0)
        .sequenceStructDepths.add(.structDepth)
    }

    // Closes the current sequence.
    mtd endSequence()
        where ends .sequenceCounts
        where ends .sequenceStructDepths
    {
        let written = .sequenceCounts.popBack()
        let depth   = .sequenceStructDepths.popBack()
        if not .sequenceCounts.isEmpty() and .sequenceStructDepths.back() == depth
        {
            deref .sequenceCounts.backPtr() = written
        }
    }

    // Does nothing: XML values need no opening mark.
    mtd beginValue() {}

    // Does nothing: XML values need no closing mark.
    mtd endValue() {}

    // Does nothing: XML sections use their containing field element.
    mtd beginSection(_: SectionKind) {}

    // Does nothing: XML sections use their containing field element.
    mtd endSection() {}

    private mtd writeInteger(value: s64) => appendDecimal(.getOutput(), value)

    private mtd writeInteger(value: u64) => appendDecimal(.getOutput(), value)

    // Writes a Boolean, number, or string as XML text.
    mtd writeNative!{NT}(value: NT)
        where ends .output.firstBucket
    {
        if not .sequenceCounts.isEmpty() and .sequenceStructDepths.back() == .structDepth
        {
            let count = .sequenceCounts.backPtr()
            if deref count
            {
                .getOutput().addNative(' '_u8)
            }

            deref count += 1
        }

        #static if NT == bool
        {
            .getOutput().addBytes(value ? "true" : "false")
        }
        else if Reflection.isFloat(NT)
        {
            StrConv.convertFloatInvariant(.getOutput(), value, .fmtFloat)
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
