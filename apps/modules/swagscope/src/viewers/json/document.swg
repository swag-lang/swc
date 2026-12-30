#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.JsonTree

using Core

private const ByteLimit = 1024 * 1024_u64
private const NodeLimit = 8 * 1024_u64

// Owns the original bytes and the ranges that address their JSON values.
struct Document
{
    bytes: Array!{u8}
    nodes: Array!{Serialization.Read.JsonNode}
    bom:   u64
}

impl Document
{
    func load(fileName: string)->Document fail
    {
        var file = try File.openReadLive(fileName)
        let size = try file.size()
        if size > ByteLimit
        {
            fail Errors.UnsupportedFormatError{texts().ui_ByteLimit}
        }

        var result: #returntype
        result.bytes.resize(size)
        if size and not try file.readExactAt(0, result.bytes.toSlice())
        {
            fail Errors.InvalidFormatError{texts().ui_Incomplete}
        }

        let bytes = result.bytes.toSlice()
        if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
        {
            result.bom = 3
        }

        var reader: Serialization.Read.Json
        result.nodes = try reader.indexValues(bytes[result.bom to], NodeLimit)
        return result
    }

    mtd const spelling(start, end: u64)->string
    {
        return cast(string, .bytes[.bom + start until .bom + end])
    }

    mtd const value(index: u64)->string
    {
        let node = ref .nodes[index]
        return .spelling(node.start, node.end)
    }

    // Produces the RFC 6901 pointer for an indexed row. A repeated name keeps the same pointer
    // on each occurrence, while the row index still identifies its own source range.
    mtd const pointer(index: u64)->String
    {
        var parents: Array!{u64}
        var selected = index
        while .nodes[selected].parent != Swag.U64.Max
        {
            parents.add(selected)
            selected = .nodes[selected].parent
        }

        var result: #returntype
        for id in parents.reversed()
        {
            let node = ref .nodes[id]
            result += '/'_u8
            if not node.keyEnd
            {
                result += Format.toString("%", node.ordinal)
                continue
            }

            var reader: Serialization.Read.Json
            expect reader.startRead(.spelling(node.keyStart, node.keyEnd))
            let key = expect reader.readNative!{String}()
            for byte in key.toString()
            {
                switch byte
                {
                case '~': result += "~0"
                case '/': result += "~1"
                default:  result += byte
                }
            }
        }

        return result
    }
}

// Truncates only at a UTF-8 character boundary. Both source spellings and decoded keys are valid.
func previewText(value: string)->String
{
    const ByteCount = 192_u64
    if value.count <= ByteCount
    {
        return safeMediaText(value)
    }

    var end = ByteCount
    while (value[end] & 0xC0) == 0x80
    {
        end -= 1
    }

    var display = safeMediaText(value[until end])
    display += "…"
    return display
}
