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
            result += '/'_u8
            for byte in .segment(id).toString()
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

    // Decodes a quoted JSON spelling that the index already validated.
    mtd const decoded(start, end: u64)->String
    {
        var reader: Serialization.Read.Json
        expect reader.startRead(.spelling(start, end))
        return expect reader.readNative!{String}()
    }

    // The unescaped reference token of a row under its parent: its name, or its array position.
    mtd const segment(index: u64)->String
    {
        let node = ref .nodes[index]
        return node.keyEnd ? .decoded(node.keyStart, node.keyEnd) : Format.toString("%", node.ordinal)
    }

    // Returns the rows an RFC 6901 pointer addresses, in source order. Repeated names make more
    // than one. The pointer is empty for the root, or starts with '/'.
    mtd const resolve(pointer: string)->Array!{u64}
    {
        var result: #returntype
        if pointer.count and pointer[0] != '/'
        {
            return result
        }

        var tokens: Array!{String}
        for at in pointer.count
        {
            let byte = pointer[at]
            if byte == '/'
            {
                tokens.add(String{})
            }
            else if byte == '~' and at + 1 < pointer.count and (pointer[at + 1] == '0' or pointer[at + 1] == '1')
            {
                // The escaped character is the next byte.
            }
            else if at and pointer[at - 1] == '~' and (byte == '0' or byte == '1')
            {
                tokens[tokens.count - 1] += byte == '0' ? '~'_u8 : '/'_u8
            }
            else
            {
                tokens[tokens.count - 1] += byte
            }
        }

        // Containers precede their children, so one pass follows every branch of the pointer.
        var depths: Array!{u64}
        var follows: Array!{bool}
        depths.resize(.nodes.count)
        follows.resize(.nodes.count)
        for ref node, index in .nodes
        {
            if node.parent == Swag.U64.Max
            {
                follows[index] = true
            }
            else
            {
                let depth = depths[node.parent] + 1
                depths[index]  = depth
                follows[index] = follows[node.parent] and depth <= tokens.count and .segment(index) == tokens[depth - 1]
            }

            if follows[index] and depths[index] == tokens.count
            {
                result.add(index)
            }
        }

        return result
    }

    // Marks the rows whose name or scalar value contains `filter`, ignoring case, and every
    // container above them.
    mtd const matching(filter: string)->Array!{bool}
    {
        var result: #returntype
        result.resize(.nodes.count)
        let wanted = String.toLower(filter)
        for ref node, index in .nodes
        {
            var found = false
            if node.keyEnd
            {
                let name = String.toLower(.decoded(node.keyStart, node.keyEnd).toString())
                found = Utf8.contains(name.toString(), wanted.toString())
            }

            if not found and node.kind != .Object and node.kind != .Array
            {
                let value = String.toLower(node.kind == .String ? .decoded(node.start, node.end).toString() : .value(index))
                found = Utf8.contains(value.toString(), wanted.toString())
            }

            if not found
            {
                continue
            }

            var at = index
            while at != Swag.U64.Max and not result[at]
            {
                result[at] = true
                at         = .nodes[at].parent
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
