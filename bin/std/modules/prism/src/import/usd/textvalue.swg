#global namespace Usd

using Core, Core.Errors

private const CancellationElements = 65536_u64

// Rows and columns of the nested parentheses of one element. A vector has no row, a scalar neither.
private struct TupleShape
{
    rows:    u32
    columns: u32
}

private func tupleShape(type: ValueType)->TupleShape
{
    let count = elementLayout(type).count
    switch type
    {
    case .Matrix2d: return {2, 2}
    case .Matrix3d: return {3, 3}
    case .Matrix4d: return {4, 4}
    default:        return {0, count > 1 ? count : 0_u32}
    }
}

// Finds names already read, by a scan while they are few and a table once they are many.
struct NameIndex
{
    names: Array!{String}
    table: HashTable!{String, u32}
}

impl NameIndex
{
    // Returns the index of `name`, adding it at the end when it is new.
    mtd findOrAdd(name: string)->{index: u32, isNew: bool}
    {
        const MaxScanned = 16

        let count = cast(u32, .names.count)
        if count <= MaxScanned
        {
            for known, index in .names where deref known == name
            {
                return {cast(u32, index), false}
            }
        }
        else if let entry = .table.tryFind(name)
        {
            return {entry.value, false}
        }

        .names.add(name)
        if count == MaxScanned
        {
            for known, index in .names
            {
                discard .table.add(deref known, cast(u32, index))
            }
        }
        else if count > MaxScanned
        {
            discard .table.add(name, count)
        }

        return {count, true}
    }
}

// Growing storage of packed numbers. The array is longer than what is written until `finish`.
private struct PackedNumbers
{
    bytes:   Array!{u8}
    written: u64
}

private impl PackedNumbers
{
    #[Swag.Inline]
    mtd add!{T}(value: T)
    {
        if .written + #sizeof(T) > .bytes.count
        {
            .bytes.resize(Math.max(.bytes.count * 2, 16 * #sizeof(T)))
        }

        Memory.copy(ref .bytes[.written], cast([*] const u8, ref value), #sizeof(T))
        .written += #sizeof(T)
    }
}

func readFloatingPoint(scanner: *TextScanner)->f64 fail
{
    let first = try scanner.peek()
    if Latin1.isDigit(first) or first == '-' or first == '.'
    {
        if first == '-' and Utf8.startsWith(scanner.text[scanner.offset + 1 to], "inf")
        {
            scanner.offset += 4
            return Swag.F64.NegInf
        }

        let parsed = catch StrConv.parseF64Invariant(scanner.text[scanner.offset to])
        {
            fail scanner.error("a number is not valid")
        }

        scanner.offset += parsed.eat
        if parsed.ovf
        {
            return first == '-' ? Swag.F64.NegInf : Swag.F64.Inf
        }

        return parsed.value
    }

    if try scanner.acceptWord("inf")
    {
        return Swag.F64.Inf
    }

    if try scanner.acceptWord("nan")
    {
        return Swag.F64.NaN
    }

    fail scanner.error("a number is expected")
}

// Reads an integer from `minimum` to `maximum` and returns its two's complement bits. A number
// with a fraction or an exponent is truncated.
private func readInteger(scanner: *TextScanner, minimum: s64, maximum: u64)->u64 fail
{
    let first      = try scanner.peek()
    let start      = scanner.offset
    let isNegative = first == '-'
    if isNegative
    {
        scanner.offset += 1
    }

    let digits     = scanner.offset
    var magnitude  = 0_u64
    var isOverflow = false
    while scanner.offset < scanner.text.count and Latin1.isDigit(scanner.text[scanner.offset])
    {
        let digit = cast(u64, scanner.text[scanner.offset] - '0')
        if magnitude > (Swag.U64.Max - digit) / 10
        {
            isOverflow = true
            magnitude  = 0
        }

        magnitude      = magnitude * 10 + digit
        scanner.offset += 1
    }

    let next = scanner.offset < scanner.text.count ? scanner.text[scanner.offset] : 0_u8
    if next == '.' or next | 32 == 'e' or scanner.offset == digits
    {
        scanner.offset = start
        let number = Math.trunc(Math.abs(try readFloatingPoint(scanner)))
        isOverflow = not (number < 18446744073709551616.0)
        magnitude  = isOverflow ? 0 : cast(u64, number)
    }

    // The magnitude of the smallest number is one more than its complement.
    let limit = isNegative ? (minimum < 0 ? cast(u64, -(minimum + 1)) + 1 : 0_u64) : maximum
    if isOverflow or magnitude > limit
    {
        fail scanner.error("the integer % is out of range", scanner.text[start until scanner.offset])
    }

    return isNegative and magnitude ? ~(magnitude - 1) : magnitude
}

private func readBool(scanner: *TextScanner)->bool fail
{
    if try scanner.isAtString()
    {
        let text = try scanner.readString("a boolean")
        return text == "true" or text == "yes" or text == "on" or text == "1"
    }

    let word = try scanner.peekWord()
    switch word
    {
    case "true", "yes", "on":
        scanner.offset += word.count
        return true

    case "false", "no", "off":
        scanner.offset += word.count
        return false
    }

    return try readFloatingPoint(scanner) != 0
}

// Reads one scalar into packed storage.
private func readScalar(scanner: *TextScanner, kind: ComponentKind, numbers: *PackedNumbers) fail
{
    switch kind
    {
    case .None:
        Swag.assert(false)

    case .Float:
        numbers.add(toSingle(try readFloatingPoint(scanner)))

    case .Double:
        numbers.add(try readFloatingPoint(scanner))

    case .Half:
        numbers.add(floatToHalf(toSingle(try readFloatingPoint(scanner))))

    case .Bool:
        numbers.add(cast(u8, try readBool(scanner)))

    case .UChar:
        numbers.add(cast(u8, try readInteger(scanner, 0, Swag.U8.Max)))

    case .UInt:
        numbers.add(cast(u32, try readInteger(scanner, 0, Swag.U32.Max)))

    case .UInt64:
        numbers.add(try readInteger(scanner, 0, Swag.U64.Max))

    case .Int64:
        numbers.add(try readInteger(scanner, Swag.S64.Min, cast(u64, Swag.S64.Max)))

    case .Int:
        let bits = try readInteger(scanner, Swag.S32.Min, cast(u64, Swag.S32.Max))
        numbers.add(cast(u32, bits & Swag.U32.Max))
    }
}

// Reads the `count` parts of a tuple, each by `part`. A comma may follow the last one.
#[Swag.Macro]
private func readTuple(scanner: *TextScanner, count: u32, part: #code)
{
    try scanner.require('(', "a tuple")
    for index in count
    {
        if index
        {
            try scanner.require(',', "a tuple")
        }

        #inject(part)
    }

    discard try scanner.accept(',')
    try scanner.require(')', "a tuple")
}

// Reads the items of a list between square brackets, each by `item`. A comma may follow the last one.
#[Swag.Macro]
func readTextList(scanner: *TextScanner, item: #code)
{
    try scanner.require('[', "a list")
    var count = 0_u64
    while not try scanner.accept(']')
    {
        #inject(item)
        count += 1
        if count % CancellationElements == 0
        {
            try checkImportCancellation("USD")
        }

        if not try scanner.accept(',')
        {
            try scanner.require(']', "a list")
            break
        }
    }
}

// Reads one element of a numeric type, with its parentheses.
private func readElement(scanner: *TextScanner,
                         type: ValueType,
                         kind: ComponentKind,
                         shape: TupleShape,
                         numbers: *PackedNumbers) fail
{
    if shape.rows
    {
        readTuple(scanner, shape.rows)
        {
            readTuple(scanner, shape.columns)
            {
                try readScalar(scanner, kind, numbers)
            }
        }

        return
    }

    if not shape.columns
    {
        try readScalar(scanner, kind, numbers)
        return
    }

    readTuple(scanner, shape.columns)
    {
        try readScalar(scanner, kind, numbers)
    }

    // Text writes the real part of a quaternion first; the packed form ends with it.
    if type == .Quath or type == .Quatf or type == .Quatd
    {
        let size  = componentSize(kind)
        var real: [8] u8
        let start = cast([*] u8, ref numbers.bytes[numbers.written - size * 4])
        Memory.copy(ref real[0], start, size)
        Memory.copyOverlapping(start, start + size, size * 3)
        Memory.copy(start + size * 3, ref real[0], size)
    }
}

private func readText(scanner: *TextScanner, type: ValueType)->String fail
{
    let next = try scanner.peek()
    if type == .AssetPath and next == '@'
    {
        return try scanner.readAssetPath()
    }

    return try scanner.readString(type == .AssetPath ? "an asset path" : "a text value")
}

// Reads the entries of a dictionary, `type name = value`, between braces. The last value given to
// a name wins.
func readDictionary(scanner: *TextScanner, depth: u32 = 0)->Array!{DictionaryEntry} fail
{
    if depth >= scanner.maxDepth
    {
        fail limitError("USD text nests dictionaries deeper than the limit of % levels", scanner.maxDepth)
    }

    var result: #returntype
    var names:  NameIndex
    try scanner.require('{', "a dictionary")
    while not try scanner.accept('}')
    {
        let acceptsSeparator = (try scanner.accept(';')) or try scanner.accept(',')
        if acceptsSeparator
        {
            continue
        }

        let typeName = try readTypeName(scanner)
        let isQuoted = try scanner.isAtString()
        var name     = isQuoted ?
                       try scanner.readString("a dictionary key") :
                       String.from(try scanner.readName("a dictionary key", ':'))
        try scanner.require('=', "a dictionary entry")

        let type = valueTypeOf(typeName)
        if type.type == .Invalid
        {
            fail scanner.error("dictionary entry \"%\" has the unknown type %", name, typeName)
        }

        try scanner.charge(#sizeof(DictionaryEntry))
        var entry: DictionaryEntry
        entry.value    = try readValue(scanner, type.type, type.isArray, depth + 1)
        entry.typeName = typeName
        let place = names.findOrAdd(name)
        entry.name = #move name
        if place.isNew
        {
            result.add(#move entry)
        }
        else
        {
            result[place.index] = #move entry
        }
    }

    return result
}

// Reads the name of a value type, with the brackets of an array.
func readTypeName(scanner: *TextScanner)->String fail
{
    var result = String.from(try scanner.readName("a type name", '.'))
    if try scanner.accept('[')
    {
        try scanner.require(']', "an array type")
        result += "[]"
    }

    return result
}

// Reads a value of a known type.
func readValue(scanner: *TextScanner, type: ValueType, isArray: bool, depth: u32 = 0)->Value fail
{
    var result: #returntype
    result.type    = type
    result.isArray = isArray
    if type == .Dictionary
    {
        result.entries = try readDictionary(scanner, depth)
        return result
    }

    let layout = elementLayout(type)
    if not layout.count
    {
        if isArray
        {
            readTextList(scanner)
            {
                try scanner.charge(#sizeof(String))
                result.strings.add(try readText(scanner, type))
            }
        }
        else
        {
            result.strings.add(try readText(scanner, type))
        }

        return result
    }

    let shape = tupleShape(type)
    var numbers: PackedNumbers
    if isArray
    {
        let next = try scanner.peek()
        if next == '['
        {
            result.bytes = try readPlainArray(scanner, type)
            if not result.bytes.isEmpty()
            {
                return result
            }
        }

        readTextList(scanner)
        {
            try readElement(scanner, type, layout.kind, shape, ref numbers)
        }
    }
    else
    {
        try readElement(scanner, type, layout.kind, shape, ref numbers)
    }

    try scanner.charge(numbers.written)
    numbers.bytes.resize(numbers.written)
    result.bytes = #move numbers.bytes
    return result
}
