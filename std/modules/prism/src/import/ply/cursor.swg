#global namespace Ply

using Core, Core.Math

// Integers a 64-bit float holds exactly.
private const MaxExactInteger = 9007199254740992_f64

// Reads the values of the body, as text words or as binary scalars.
struct Cursor
{
    bytes:    [..] const u8
    offset:   u64
    encoding: Encoding
}

private func truncatedError()->Errors.InvalidFormatError
    => invalidError("PLY body ends before every value is read")

private impl Cursor
{
    #[Swag.Inline]
    mtd skipSpaces()
    {
        while .offset < .bytes.count and .bytes[.offset] <= ' '
        {
            .offset += 1
        }
    }

    // Returns the next word of a text body.
    mtd readWord()->string fail
    {
        .skipSpaces()
        let start = .offset
        while .offset < .bytes.count and .bytes[.offset] > ' '
        {
            .offset += 1
        }

        if start == .offset
        {
            fail truncatedError()
        }

        return cast(string, .bytes[start until .offset])
    }

    // Reads a decimal number, or any spelling of NaN.
    mtd readNumber()->f64 fail
    {
        .skipSpaces()
        let plain = plainF64(.bytes, .offset)
        if plain.end and (plain.end == .bytes.count or .bytes[plain.end] <= ' ')
        {
            .offset = plain.end
            return plain.value
        }

        // C libraries write `-nan`, `nan(ind)` or `-1.#IND` for a missing measurement.
        let word      = try .readWord()
        let magnitude = word[0] == '-' ? word[1 to] : word
        if Utf8.startsWith(magnitude, "nan") or
           Utf8.startsWith(magnitude, "NaN") or
           Utf8.startsWith(magnitude, "1.#")
        {
            return Swag.F64.NaN
        }

        let parsed = catch StrConv.parseF64Invariant(word) as e
        {
            fail invalidError("PLY body needs a number, found \"%\": %", excerpt(word), Errors.message(e))
        }

        if parsed.eat != word.count or parsed.ovf
        {
            fail invalidError("PLY body needs a number, found \"%\"", excerpt(word))
        }

        return parsed.value
    }

    // Reports whether the line holds nothing more.
    mtd const isAtLineEnd()->bool
    {
        var next = .offset
        while next < .bytes.count and (.bytes[next] == ' ' or .bytes[next] == '\t')
        {
            next += 1
        }

        return next == .bytes.count or .bytes[next] == '\n' or .bytes[next] == '\r'
    }

    // Moves past `size` bytes of a binary body and returns the first one.
    #[Swag.Inline]
    mtd take(size: u64)->*const u8 fail
    {
        if size > .bytes.count - .offset
        {
            fail truncatedError()
        }

        let source = .bytes.buffer + .offset
        .offset += size
        return source
    }

    #[Swag.Inline]
    mtd const load!{T}(source: *const u8)->T
    {
        let value = deref cast(*const T, source)
        return .encoding == .BinaryBig ? Math.bigEndianToNative(value) : Math.littleEndianToNative(value)
    }
}

impl Cursor
{
    // Reports whether the bytes left can hold every row of `element`, which bounds what a count
    // of the header can make the importer allocate.
    mtd const holds(element: *const Element)->bool
    {
        if element.properties.isEmpty()
        {
            return true
        }

        // A text value takes a digit and a separator, which the last one can omit.
        let left = .bytes.count - .offset
        return .encoding == .Ascii ?
               element.count <= (left + 1) / (element.textRowValues() * 2) :
               element.count <= left / element.rowBytes
    }

    mtd readScalar(type: ScalarType)->f64 fail
    {
        if .encoding == .Ascii
        {
            return try .readNumber()
        }

        let source = try .take(scalarSize(type))
        switch #complete type
        {
        case .None: unreachable
        case .S8:   return cast(f64, deref cast(*const s8, source))
        case .U8:   return cast(f64, deref source)
        case .S16:  return cast(f64, cast #bit(s16, .load!{u16}(source)))
        case .U16:  return cast(f64, .load!{u16}(source))
        case .S32:  return cast(f64, cast #bit(s32, .load!{u32}(source)))
        case .U32:  return cast(f64, .load!{u32}(source))
        case .F32:  return cast(f64, cast #bit(f32, .load!{u32}(source)))
        case .F64:  return cast #bit(f64, .load!{u64}(source))
        }
    }

    // Reads a scalar that has to be an integer, whatever its type.
    mtd readInteger(type: ScalarType)->s64 fail
    {
        // Indices of a triangle list are nearly always of these types.
        if .encoding != .Ascii and (type == .S32 or type == .U32)
        {
            let value = .load!{u32}(try .take(4))
            return type == .S32 ? cast(s64, cast #bit(s32, value)) : cast(s64, value)
        }

        let value = try .readScalar(type)
        if not (Math.abs(value) <= MaxExactInteger) or value != Math.trunc(value)
        {
            fail invalidError("PLY list needs integers, found %", value)
        }

        return cast(s64, value)
    }

    // Reads the number of items of a list. Every item takes at least a byte, so a count the bytes
    // left cannot hold fails here.
    mtd readCount(type: ScalarType)->u64 fail
    {
        let count = try .readInteger(type)
        if count < 0
        {
            fail invalidError("PLY list has a negative count, %", count)
        }

        if cast(u64, count) > .bytes.count - .offset
        {
            fail truncatedError()
        }

        return cast(u64, count)
    }

    // Moves past `values` scalars that take `bytes` bytes in a binary body.
    mtd skip(values, bytes: u64) fail
    {
        if .encoding != .Ascii
        {
            discard try .take(bytes)
            return
        }

        for _ in values
        {
            discard try .readWord()
        }
    }

    // Moves past a property the scene does not use.
    mtd skipProperty(property: *const Property) fail
    {
        if not property.isList
        {
            try .skip(property.values, property.bytes)
            return
        }

        if property.canBeMissing and .encoding == .Ascii and .isAtLineEnd()
        {
            return
        }

        let count = try .readCount(property.countType)
        try .skip(count, count * scalarSize(property.type))
    }
}
