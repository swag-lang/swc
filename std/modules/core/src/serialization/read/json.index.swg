#global #[Swag.StrictSafety]
#global namespace Serialization
#global namespace Read

using Core.Errors

// Identifies the kind of value described by a JSON index entry.
public enum JsonKind
{
    Object      // A sequence of named properties.
    Array       // A sequence of unnamed elements.
    String      // A quoted string, including any escape sequences.
    Number      // A number in its original decimal spelling.
    Boolean     // Either `true` or `false`.
    Null        // The literal `null`.
}

// Describes one value in the document indexed by [[Core.Serialization.Read.Json.indexValues]].
public struct JsonNode
{
    public start:    u64          // First byte of the value in the input.
    public end:      u64          // Exclusive end of the value in the input.
    public keyStart: u64          // First byte of the quoted property name, or zero without a name.
    public keyEnd:   u64          // Exclusive end of the quoted property name, or zero without a name.
    public parent:   u64 = Swag.U64.Max     // Index of the enclosing object or array, or `Swag.U64.Max` at the root.
    public ordinal:  u64          // Zero-based position within the parent.
    public kind:     JsonKind     // Kind of the value.
}

public impl Json
{
    // Indexes a UTF-8 JSON document into byte ranges, with each container before its children.
    //
    // Offsets are relative to `input` and the returned index owns no source bytes. Object
    // properties keep their encounter order, including repeated names. Each array element and
    // property value contributes one node. The call fails with a syntax error for malformed
    // input or with [[Core.Errors.UnsupportedFormatError]] if the index would exceed `nodeLimit`.
    mtd indexValues(input: [..] const u8, nodeLimit: u64)->Array!{JsonNode} fail
        where .pendingProperties keeps input
        where .properties keeps input
        where .scanIndexes keeps input
        where .source keeps input
        where ends me
    {
        try .startRead(input)
        var result: #returntype
        try .indexValue(ref result, {}, 0, nodeLimit)
        try .endRoot()
        return result
    }

    private mtd indexValue(nodes: *Array!{JsonNode}, address: JsonNode, depth: u32, nodeLimit: u64) fail
        where ends .stringRanges
        where .stringRanges apart from nodes
        where ends nodes.buffer
        where nodes.buffer apart from me
    {
        if nodes.count >= nodeLimit
        {
            fail UnsupportedFormatError{"JSON document exceeds the node limit"}
        }

        if depth >= 64
        {
            fail .getError("JSON nesting is too deep")
        }

        .zapBlanks()
        var value = address
        value.start = .stream.position()
        let opening = .peekByte()
        switch opening
        {
        case '{':      value.kind = .Object
        case '[':      value.kind = .Array
        case '"':      value.kind = .String
        case 't', 'f': value.kind = .Boolean
        case 'n':      value.kind = .Null
        default:       value.kind = .Number
        }

        let index = nodes.count
        nodes.add(value)
        if value.kind == .Array or value.kind == .Object
        {
            try .indexChildren(nodes, index, opening, depth + 1, nodeLimit)
        }
        else
        {
            try .skipScalar(opening)
        }

        nodes[index].end = .stream.position()
    }

    private mtd indexChildren(nodes: *Array!{JsonNode}, parent: u64, opening: u8, depth: u32, nodeLimit: u64) fail
        where ends .stringRanges
        where .stringRanges apart from nodes
        where ends nodes.buffer
        where nodes.buffer apart from me
    {
        let object  = opening == '{'
        let closing = object ? '}'_u8 : ']'_u8
        .stream.advance()
        .zapBlanks()
        if .peekByte() == closing
        {
            .stream.advance()
            return
        }

        var ordinal: u64
        for
        {
            var child: JsonNode = {parent: parent, ordinal: ordinal}
            if object
            {
                child.keyStart = .stream.position()
                try .readString(null)
                child.keyEnd = .stream.position()
                .zapBlanks()
                try .expectByte(':', "JSON property is missing a colon after its name")
            }

            try .indexValue(nodes, child, depth, nodeLimit)
            ordinal += 1
            .zapBlanks()
            let separator = .readByte()
            if separator == closing
            {
                return
            }

            if separator != ','
            {
                fail .getError("JSON container needs a comma between values")
            }

            .zapBlanks()
            if .peekByte() == closing
            {
                fail .getError("JSON container has a trailing comma")
            }
        }
    }
}
