#global namespace Fbx

using Core, Core.Math

// An index that names no element, object, node or vertex.
const Missing = Swag.U32.Max

// Elements nested deeper than this are refused. Real files stay under ten levels.
const MaxElementDepth = 64_u32

private const MaxElements = 4 * 1024 * 1024_u64
private const MaxValues   = 16 * 1024 * 1024_u64

// Deflate cannot expand its input by more than about 1032 to 1.
private const MaxInflateRatio = 1032_u64

enum ValueKind
{
    Integer
    Real
    Text      // Characters, quoted or bare.
    Bytes     // Opaque binary content.
    Array     // Numbers left encoded until [[Document.reals]] or [[Document.integers]] reads them.
}

// One value of an element. Text and arrays borrow the bytes of the file.
struct Value
{
    kind:    ValueKind
    element: u8       // Letter of a binary array's element type, or zero for the text of an ASCII array.
    packed:  bool     // Whether `data` is a zlib stream.
    count:   u64      // Numbers in an array.
    integer: s64
    real:    f64
    data:    [..] const u8 = []
}

// A named element of the document tree, linked to its siblings in file order.
struct Element
{
    name:       string
    firstValue: u32
    valueCount: u32
    firstChild: u32 = Missing
    next:       u32 = Missing
}

// First version whose objects have a number, a separate geometry, and their animation beside them.
const FirstNumberedVersion = 7000_u32

// The tree both containers decode to. Element zero is the document itself.
#[Swag.NoCopy]
struct Document
{
    elements: Array!{Element}
    values:   Array!{Value}
    version:  u32
    ascii:    bool
    swapped:  bool     // Whether binary arrays store the high byte of their numbers first.
}

impl Document
{
    // Appends an element after `previous`, the last child `parent` has.
    mtd addElement(parent, previous: u32, name: string)->u32 fail
    {
        if .elements.count >= MaxElements
        {
            fail limitError("FBX document exceeds the limit of % elements", MaxElements)
        }

        if .elements.count % 4096 == 0
        {
            try checkImportCancellation("FBX")
        }

        let index = cast(u32, .elements.count)
        .elements.add({name: name, firstValue: cast(u32, .values.count)})
        if previous != Missing
        {
            .elements[previous].next = index
        }
        else if index
        {
            .elements[parent].firstChild = index
        }

        return index
    }

    // Appends a value to `element`, the last element added.
    mtd addValue(element: u32, value: Value) fail
    {
        if .values.count >= MaxValues
        {
            fail limitError("FBX document exceeds the limit of % values", MaxValues)
        }

        .values.add(value)
        .elements[element].valueCount += 1
    }
}

impl Document
{
    // Returns the first child of `element` called `name`, or `Missing`.
    mtd const child(element: u32, name: string)->u32
    {
        return element == Missing ? Missing : .named(.elements[element].firstChild, name)
    }

    // Returns the next sibling of `element` with the same name, or `Missing`.
    mtd const nextNamed(element: u32)->u32 => .named(.elements[element].next, .elements[element].name)

    private mtd const named(first: u32, name: string)->u32
    {
        var index = first
        while index != Missing and .elements[index].name != name
        {
            index = .elements[index].next
        }

        return index
    }

    // Returns value `index` of `element`, or null when the element is missing or shorter.
    mtd const value(element: u32, index = 0_u32)->maybe *const Value
    {
        if element == Missing or index >= .elements[element].valueCount
        {
            return null
        }

        return ref .values[.elements[element].firstValue + index]
    }

    mtd const integer(element: u32, index = 0_u32, fallback = 0_s64)->s64
    {
        let value = .value(element, index)
        if not value
        {
            return fallback
        }

        switch value.kind
        {
        case .Integer: return value.integer
        case .Real:    return Math.abs(value.real) < 9.0e18 ? cast(s64, value.real) : fallback
        default:       return fallback
        }
    }

    // Returns a finite number, `fallback` when the value is absent, is not a number, or is not finite.
    mtd const real(element: u32, index = 0_u32, fallback = 0_f64)->f64
    {
        let value = .value(element, index)
        if not value
        {
            return fallback
        }

        switch value.kind
        {
        case .Integer: return cast(f64, value.integer)
        case .Real:    return Math.isFinite(value.real) ? value.real : fallback
        default:       return fallback
        }
    }

    // Returns a letter, which an ASCII file writes as a word and a binary one as a number, or zero.
    mtd const letter(element: u32, index = 0_u32)->u8
    {
        let text = .text(element, index)
        if text.count
        {
            return text.count == 1 ? text[0] : 0
        }

        let code = .integer(element, index)
        return code > 0 and code < 0x80 ? cast(u8, code) : 0
    }

    // Reports whether the objects of the document are known by name, as versions 6.x write them.
    mtd const isNamed()->bool => .version < FirstNumberedVersion

    // Reports whether Blender wrote the document.
    mtd const isFromBlender()->bool
    {
        return Utf8.startsWith(.text(.child(0, "Creator")), "Blender") or
               Utf8.startsWith(.text(.child(.child(0, "FBXHeaderExtension"), "Creator")), "Blender")
    }

    // Returns the element listing the properties of `element`, or `Missing`.
    mtd const propertiesOf(element: u32)->u32 => .child(element, .isNamed() ? "Properties60" : "Properties70")

    // Returns the first property of the list `properties`, or `Missing`.
    mtd const firstProperty(properties: u32)->u32 => .child(properties, .isNamed() ? "Property" : "P")

    // Returns where the value of a property starts: after its name, its types and its flags.
    mtd const propertyValue()->u32 => .isNamed() ? 3 : 4

    mtd const text(element: u32, index = 0_u32)->string
    {
        let value = .value(element, index)
        return value and value.kind == .Text ? cast(string, value.data) : ""
    }

    // Decodes the numbers of `element`, an array or a list of scalars, at most `limit` of them.
    mtd const reals(element: u32, limit: u64)->Array!{f64} fail => try .numbers!{f64}(element, limit)

    // Decodes the integers of `element`, an array or a list of scalars, at most `limit` of them.
    mtd const integers(element: u32, limit: u64)->Array!{s64} fail => try .numbers!{s64}(element, limit)

    private mtd const numbers!{T}(element: u32, limit: u64)->Array!{T} fail
    {
        var result: #returntype
        let first = .value(element)
        if not first
        {
            return result
        }

        let name  = .elements[element].name
        let count = first.kind == .Array ? first.count : .elements[element].valueCount
        if count > limit
        {
            fail limitError("FBX % holds % numbers, beyond the limit of %", name, count, limit)
        }

        try checkImportCancellation("FBX")
        if first.kind != .Array
        {
            result.reserve(count)
            for index in cast(u32, count)
            {
                let value = unwrap .value(element, index)
                switch value.kind
                {
                case .Integer: result.add(cast(T, value.integer))
                case .Real:    result.add(try numberOf!{T}(value.real, name))
                default:       fail invalidError("FBX % holds a value that is not a number", name)
                }
            }

            return result
        }

        if not first.element
        {
            try parseNumbers!{T}(ref result, first, name)
            return result
        }

        // Check the declared size against what the bytes can hold before allocating it.
        let size  = elementSize(first.element)
        let total = first.count * size
        var bytes = first.data
        var unpacked: Array!{u8}
        if first.packed
        {
            if total > (first.data.count + 1) * MaxInflateRatio
            {
                fail invalidError("FBX % declares % numbers, more than its compressed bytes can hold", name, count)
            }

            var zlib: Compress.ZLib
            unpacked = catch zlib.decompress(first.data, total, total) as e
            {
                fail invalidError("FBX % cannot be decompressed: %", name, Errors.message(e))
            }

            bytes = unpacked.toSlice()
        }

        if bytes.count != total
        {
            fail invalidError("FBX % declares % numbers but holds % bytes", name, count, bytes.count)
        }

        result.reserve(count)
        for index in count
        {
            let offset = index * size
            switch first.element
            {
            case 'f': result.add(try numberOf!{T}(readF32(bytes, offset, .swapped), name))
            case 'd': result.add(try numberOf!{T}(readF64(bytes, offset, .swapped), name))
            case 'l': result.add(cast(T, cast #bit(s64, readU64(bytes, offset, .swapped))))
            case 'i': result.add(cast(T, cast #bit(s32, readU32(bytes, offset, .swapped))))
            default:  result.add(cast(T, cast #bit(s8, bytes[offset])))
            }
        }

        return result
    }
}

// Returns the bytes of one number of a binary array of type `letter`, or zero for an unknown type.
func elementSize(letter: u8)->u64
{
    switch letter
    {
    case 'd', 'l': return 8
    case 'f', 'i': return 4
    case 'b', 'c': return 1
    default:       return 0
    }
}

private func numberOf!{T}(value: f64, name: string)->T fail
{
    #static if T == s64
    {
        if not (Math.abs(value) < 9.0e18)
        {
            fail invalidError("FBX % holds a number that is not an integer", name)
        }
    }
    else
    {
        discard name
    }

    return cast(T, value)
}

private func isSeparator(c: u8)->bool => c == ',' or Latin1.isSpace(c)

// Reads the comma-separated numbers of an ASCII array.
private func parseNumbers!{T}(result: *Array!{T}, value: *const Value, name: string) fail
{
    let bytes = value.data

    // Every number takes two characters but the last, so the count cannot be a lie that allocates.
    result.reserve(Math.min(value.count, bytes.count / 2 + 1))
    var offset = 0_u64
    while true
    {
        while offset < bytes.count and isSeparator(bytes[offset])
        {
            offset += 1
        }

        if offset == bytes.count
        {
            break
        }

        let start = offset
        while offset < bytes.count and not isSeparator(bytes[offset])
        {
            offset += 1
        }

        let token = cast(string, bytes[start until offset])
        #static if T == s64
        {
            let number = try parseNumber(token)
            result.add(number.kind == .Integer ? number.integer : try numberOf!{T}(number.real, name))
        }
        else
        {
            result.add((try parseNumber(token)).real)
        }

        if result.count > value.count
        {
            break
        }
    }

    if result.count != value.count
    {
        fail invalidError("FBX % does not hold the % numbers it declares", name, value.count)
    }
}

// Reads one ASCII number. `real` always holds the value; `integer` does for an integer token.
func parseNumber(token: string)->Value fail
{
    // Exporters print the C runtime's spellings of numbers that are not finite.
    let digits = Utf8.startsWith(token, "-") or Utf8.startsWith(token, "+") ? token[1 to] : token
    if Utf8.contains(token, '#'_u8) or
       Utf8.startsWith(digits, "nan", .Latin1NoCase) or
       Utf8.startsWith(digits, "inf", .Latin1NoCase)
    {
        return {kind: .Real, real: Swag.F64.NaN}
    }

    var isInteger = digits.count > 0
    for c in digits where not Latin1.isDigit(c)
    {
        isInteger = false
        break
    }

    if isInteger
    {
        let integer = catch StrConv.parseS64(token) as e
        {
            fail invalidError("FBX number \"%\" is not valid: %", token, Errors.message(e))
        }

        if not integer.ovf and integer.eat == token.count
        {
            return {kind: .Integer, integer: integer.value, real: cast(f64, integer.value)}
        }
    }

    let real = catch StrConv.parseF64Invariant(token) as e
    {
        fail invalidError("FBX number \"%\" is not valid: %", token, Errors.message(e))
    }

    if real.eat != token.count
    {
        fail invalidError("FBX number \"%\" is not valid", token)
    }

    return {kind: .Real, real: real.value}
}
