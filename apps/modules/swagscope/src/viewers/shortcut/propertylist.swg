#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Shortcut

using Core

private const PropertyListMagic   = "bplist00"
private const PropertyListTrailer = 32_u64
private const PropertyEntryLimit  = 256_u64
private const PropertyTextLimit   = 64 * 1024_u64

// Reports whether a file begins as a binary property list, the compact form macOS writes.
func isBinaryPropertyList(head: [..] const u8)->bool => Utf8.startsWith(head, PropertyListMagic)

// One object of a binary property list: its kind, its length, and where its content starts.
private struct PropertyObject
{
    kind:  u8      // High half of the marker byte.
    count: u64     // Bytes, UTF-16 units, or entries.
    start: u64
}

private struct PropertyListReader
{
    bytes:         [..] const u8 = cast([..] const u8, "")
    offsetSize:    u64
    referenceSize: u64
    objects:       u64
    table:         u64     // Position of the offset table, after every object.
}

private impl PropertyListReader
{
    mtd const number(offset, size: u64)->u64 fail
    {
        if not size or size > 8 or offset > .bytes.count or size > .bytes.count - offset
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        var result = 0_u64
        for index in size
        {
            result = (result << 8) | .bytes[offset + index]
        }

        return result
    }

    mtd const object(index: u64)->PropertyObject fail
    {
        if index >= .objects
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let offset = try .number(.table + index * .offsetSize, .offsetSize)
        if offset >= .table
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let marker = .bytes[offset]
        var result = PropertyObject{kind: marker >> 4, count: marker & 0x0F, start: offset + 1}

        // A length that does not fit in the marker follows it as an integer object of its own.
        if result.count == 0x0F
        {
            let size = 1_u64 << (try .number(result.start, 1) & 0x0F)
            result.count = try .number(result.start + 1, size)
            result.start += 1 + size
        }

        return result
    }

    // Returns a string object as text, or nothing for an object of another kind.
    mtd const text(index: u64)->String fail
    {
        const Ascii = 5_u8
        const Wide  = 6_u8

        let item = try .object(index)
        if item.kind != Ascii and item.kind != Wide
        {
            return {}
        }

        if item.count > PropertyTextLimit
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        let size = item.kind == Wide ? item.count * 2 : item.count
        if item.start > .table or size > .table - item.start
        {
            fail Errors.InvalidFormatError{texts().err_Invalid}
        }

        return Text.decode(.bytes[item.start until item.start + size], item.kind == Wide ? .Utf16Be : .Utf8)
    }
}

// Returns the text under `key` in the dictionary at the root of a binary property list, or an empty
// text when there is none.
func binaryPropertyText(bytes: [..] const u8, key: string)->String fail
{
    const Dictionary = 0x0D_u8

    if not isBinaryPropertyList(bytes) or bytes.count < PropertyListMagic.count + PropertyListTrailer
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    // The trailer closes the file: two sizes, then the object count, the root, and the table.
    let trailer = bytes.count - PropertyListTrailer
    var reader  = PropertyListReader{bytes: bytes, offsetSize: bytes[trailer + 6], referenceSize: bytes[trailer + 7]}
    reader.objects = try reader.number(trailer + 8, 8)
    let root = try reader.number(trailer + 16, 8)
    reader.table = try reader.number(trailer + 24, 8)
    if reader.table > trailer or
       not reader.offsetSize or
       reader.objects > (trailer - reader.table) / reader.offsetSize
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    let dictionary = try reader.object(root)
    if dictionary.kind != Dictionary or dictionary.count > PropertyEntryLimit
    {
        fail Errors.InvalidFormatError{texts().err_Invalid}
    }

    // Every key reference comes first, then every value reference, in the same order.
    for index in dictionary.count
    {
        let reference = try reader.number(dictionary.start + index * reader.referenceSize, reader.referenceSize)
        let name      = try reader.text(reference)
        if name == key
        {
            let position = dictionary.start + (dictionary.count + index) * reader.referenceSize
            let value    = try reader.number(position, reader.referenceSize)
            return try reader.text(value)
        }
    }

    return {}
}
