#global namespace Fbx

using Core, Core.Math

// A binary file starts with this text, a zero, 0x1A, a byte-order mark, then the version.
private const Signature    = "Kaydara FBX Binary  "
private const HeaderBytes  = 27_u64
private const WideVersion  = 7500_u32     // First version whose records hold 64-bit offsets.
private const NarrowRecord = 13_u64
private const WideRecord   = 25_u64
private const FirstVersion = 6000_u32
private const LastVersion  = 7999_u32

func isBinary(head: [..] const u8)->bool
    => head.count > Signature.count and Utf8.startsWith(head, Signature) and head[Signature.count] == 0

func checkVersion(version: u32) fail
{
    if version < FirstVersion or version > LastVersion
    {
        fail unsupportedError("FBX version % is not supported: only versions 6.x and 7.x are read", version)
    }
}

private struct BinaryReader
{
    bytes:    [..] const u8
    offset:   u64
    document: *Document
    wide:     bool
    swapped:  bool     // Whether the file stores the high byte of its numbers first.
}

func parseBinary(bytes: [..] const u8, document: *Document) fail
    where ends document.elements
    where ends document.values
{
    if bytes.count < HeaderBytes
    {
        fail invalidError("FBX header is truncated")
    }

    document.swapped = bytes[Signature.count + 2] != 0
    document.version = readInteger!{u32}(bytes, HeaderBytes - 4, document.swapped)
    try checkVersion(document.version)
    var reader = BinaryReader{bytes, HeaderBytes, document, document.version >= WideVersion, document.swapped}
    discard try document.addElement(Missing, Missing, "")
    try reader.readChildren(0, bytes.count, 0)
}

private impl BinaryReader
{
    // Reads the records up to `end`, or up to the empty record that closes a list.
    mtd readChildren(parent: u32, end: u64, depth: u32) fail
    {
        if depth > MaxElementDepth
        {
            fail limitError("FBX elements are nested deeper than the limit of %", MaxElementDepth)
        }

        let recordBytes = .wide ? WideRecord : NarrowRecord
        var previous    = Missing
        while .offset < end
        {
            let start = .offset
            if end - start < recordBytes
            {
                fail invalidError("FBX record at byte % is truncated", start)
            }

            let next       = .headerNumber(start, 0)
            let valueCount = .headerNumber(start, 1)
            let valueBytes = .headerNumber(start, 2)
            let nameBytes  = cast(u64, .bytes[start + recordBytes - 1])
            .offset = start + recordBytes
            if not next
            {
                return
            }

            if next > end or
               next < .offset or
               nameBytes > next - .offset or
               valueBytes > next - .offset - nameBytes
            {
                fail invalidError("FBX record at byte % does not fit in its parent", start)
            }

            let name    = cast(string, .bytes[.offset until .offset + nameBytes])
            let element = try .document.addElement(parent, previous, name)
            previous = element
            .offset  += nameBytes

            let valueEnd = .offset + valueBytes
            for _ in valueCount
            {
                try .readValue(element, valueEnd)
            }

            if .offset != valueEnd
            {
                fail invalidError("FBX record at byte % holds more bytes than its values use", start)
            }

            try .readChildren(element, next, depth + 1)
            .offset = next
        }
    }

    // Returns number `index` of the record header at `start`.
    mtd const headerNumber(start, index: u64)->u64
        => .wide ? readInteger!{u64}(.bytes, start + index * 8, .swapped) : readInteger!{u32}(.bytes, start + index * 4, .swapped)

    // Moves past `size` bytes, which must end before `end`, and returns where they start.
    mtd take(size, end: u64)->u64 fail
    {
        if size > end - .offset
        {
            fail invalidError("FBX value at byte % is truncated", .offset)
        }

        let start = .offset
        .offset += size
        return start
    }

    mtd readValue(element: u32, end: u64) fail
    {
        let letter = .bytes[try .take(1, end)]
        var value: Value
        switch letter
        {
        case 'Y':
            value.integer = cast #bit(s16, readInteger!{u16}(.bytes, try .take(2, end), .swapped))

        case 'B', 'C', 'Z':
            value.integer = cast #bit(s8, .bytes[try .take(1, end)])

        case 'I':
            value.integer = cast #bit(s32, readInteger!{u32}(.bytes, try .take(4, end), .swapped))

        case 'L':
            value.integer = cast #bit(s64, readInteger!{u64}(.bytes, try .take(8, end), .swapped))

        case 'F':
            value.kind = .Real
            value.real = readF32(.bytes, try .take(4, end), .swapped)

        case 'D':
            value.kind = .Real
            value.real = readF64(.bytes, try .take(8, end), .swapped)

        case 'S', 'R':
            let size  = cast(u64, readInteger!{u32}(.bytes, try .take(4, end), .swapped))
            let start = try .take(size, end)
            value.kind = letter == 'S' ? .Text : .Bytes
            value.data = .bytes[start until start + size]

        case 'f', 'd', 'l', 'i', 'b', 'c':
            let header   = try .take(12, end)
            let encoding = readInteger!{u32}(.bytes, header + 4, .swapped)
            let size     = cast(u64, readInteger!{u32}(.bytes, header + 8, .swapped))
            if encoding > 1
            {
                fail unsupportedError("FBX array at byte % has the unknown encoding %", header, encoding)
            }

            value.kind    = .Array
            value.element = letter
            value.packed  = encoding == 1
            value.count   = readInteger!{u32}(.bytes, header, .swapped)

            // The stored size of a plain array is not always filled in.
            let stored = value.packed ? size : value.count * elementSize(letter)
            let start  = try .take(stored, end)
            value.data = .bytes[start until start + stored]

        default:
            fail invalidError("FBX value at byte % has the unknown type %", .offset - 1, letter)
        }

        try .document.addValue(element, value)
    }
}
