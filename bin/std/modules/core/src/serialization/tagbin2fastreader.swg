#global namespace Serialization
#global namespace TagBin2
#global public

using Swag, Core.Errors

// Reads a TagBin v2 document straight into a reflected record, following a pre-resolved
// [[FastRecord]] plan. It enforces the same framing, canonical-varint, ordering, UTF-8, and
// resource-limit rules as the general reader, and validates unknown fields the same way.
#[Swag.NoDoc]
struct FastReader
{
    input:           const [..]u8
    valueNodes:      u64
    fieldNodeCount:  u64
    allocationBytes: u64
}

impl FastReader
{
    private mtd charge(bytes: u64) fail
    {
        try Serialization.TagBin2.chargeDecodedAllocationBudget(&.allocationBytes, bytes)
    }

    private mtd chargeElements(count, elementSize: u64) fail
    {
        if elementSize and count > Swag.U64.Max / elementSize
        {
            fail SerializationError{"TagBin v2 decoded allocation budget exceeded"}
        }

        try .charge(count * elementSize)
    }

    // Reads a canonical varint that must end before `end`.
    private mtd varint(pos: *u64, end: u64)->u64 fail
    {
        let buffer = .input.buffer
        var index  = pos[]
        if index >= end
        {
            fail SerializationError{"TagBin v2 varint is truncated"}
        }

        let first = buffer[index]
        index += 1
        if first < 0x80
        {
            pos[] = index
            return first
        }

        var value = cast(u64, first & 0x7F)
        var shift = 7_u32
        while shift < 70
        {
            if index >= end
            {
                fail SerializationError{"TagBin v2 varint is truncated"}
            }

            let byte = buffer[index]
            index += 1
            if shift == 63 and byte > 1
            {
                fail SerializationError{"TagBin v2 varint exceeds u64"}
            }

            value |= cast(u64, byte & 0x7F) << shift
            if byte < 0x80
            {
                if not byte
                {
                    fail SerializationError{"TagBin v2 contains a noncanonical varint"}
                }

                pos[] = index
                return value
            }

            shift += 7
        }

        fail SerializationError{"TagBin v2 varint is too long"}
    }

    // Reads a value header and returns the offset just past its payload.
    private mtd header(pos: *u64, end: u64, kind: *u8)->u64 fail
    {
        if pos[] >= end
        {
            fail SerializationError{"TagBin v2 value is truncated"}
        }

        kind[] = .input.buffer[pos[]]
        pos[] += 1
        let length = try .varint(pos, end)
        if length > Serialization.TagBin2.MaxValueBytes or length > end - pos[]
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        .valueNodes += 1
        if .valueNodes > Serialization.TagBin2.MaxNodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        return pos[] + length
    }

    private mtd signed(pos: *u64, end: u64, kind: u8, exact: bool)->s64 fail
    {
        if kind != 3
        {
            fail SerializationError{"TagBin v2 signed value has the wrong kind"}
        }

        let encoded = try .varint(pos, end)
        if exact and pos[] != end
        {
            fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
        }

        return cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
    }

    private mtd unsigned(pos: *u64, end: u64, kind: u8, exact: bool)->u64 fail
    {
        if kind != 4
        {
            fail SerializationError{"TagBin v2 unsigned value has the wrong kind"}
        }

        let decoded = try .varint(pos, end)
        if exact and pos[] != end
        {
            fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
        }

        return decoded
    }

    // Stores one numeric element of a scalar kind at `destination`, range-checked.
    private mtd storeScalar(kind: FastKind, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8, exact: bool) fail
    {
        switch kind
        {
        case .S8, .PackedS8:
            let value = try .signed(pos, end, nodeKind, exact)
            if value < Swag.S8.Min or value > Swag.S8.Max
            {
                fail SerializationError{"TagBin v2 signed value does not fit s8"}
            }

            cast(*s8, destination)[] = cast(s8, value)

        case .S16, .PackedS16:
            let value = try .signed(pos, end, nodeKind, exact)
            if value < Swag.S16.Min or value > Swag.S16.Max
            {
                fail SerializationError{"TagBin v2 signed value does not fit s16"}
            }

            cast(*s16, destination)[] = cast(s16, value)

        case .S32, .PackedS32:
            let value = try .signed(pos, end, nodeKind, exact)
            if value < Swag.S32.Min or value > Swag.S32.Max
            {
                fail SerializationError{"TagBin v2 signed value does not fit s32"}
            }

            cast(*s32, destination)[] = cast(s32, value)

        case .S64, .PackedS64:
            cast(*s64, destination)[] = try .signed(pos, end, nodeKind, exact)

        case .U8:
            let value = try .unsigned(pos, end, nodeKind, exact)
            if value > Swag.U8.Max
            {
                fail SerializationError{"TagBin v2 unsigned value does not fit u8"}
            }

            cast(*u8, destination)[] = cast(u8, value)

        case .U16, .PackedU16:
            let value = try .unsigned(pos, end, nodeKind, exact)
            if value > Swag.U16.Max
            {
                fail SerializationError{"TagBin v2 unsigned value does not fit u16"}
            }

            cast(*u16, destination)[] = cast(u16, value)

        case .U32, .PackedU32:
            let value = try .unsigned(pos, end, nodeKind, exact)
            if value > Swag.U32.Max
            {
                fail SerializationError{"TagBin v2 unsigned value does not fit u32"}
            }

            cast(*u32, destination)[] = cast(u32, value)

        case .U64, .PackedU64:
            cast(*u64, destination)[] = try .unsigned(pos, end, nodeKind, exact)

        case .F32, .PackedF32:
            if nodeKind != 5 or end - pos[] != 4
            {
                fail SerializationError{"TagBin v2 binary32 payload must contain four bytes"}
            }

            Memory.copy(destination, .input.buffer + pos[], 4)
            pos[] += 4

        case .F64, .PackedF64:
            if nodeKind != 6 or end - pos[] != 8
            {
                fail SerializationError{"TagBin v2 binary64 payload must contain eight bytes"}
            }

            Memory.copy(destination, .input.buffer + pos[], 8)
            pos[] += 8

        default:
            fail SerializationError{"TagBin v2 native type is unsupported"}
        }
    }

    // Size in bytes of one element of a packed or scalar kind.
    private func elementSize(kind: FastKind)->u64
    {
        switch kind
        {
        case .PackedS8:               return 1
        case .PackedS16, .PackedU16:  return 2
        case .PackedS32, .PackedU32, .PackedF32: return 4
        default:                      return 8
        }
    }

    private func scalarOf(kind: FastKind)->FastKind
    {
        switch kind
        {
        case .PackedS8:  return .S8
        case .PackedS16: return .S16
        case .PackedS32: return .S32
        case .PackedS64: return .S64
        case .PackedU16: return .U16
        case .PackedU32: return .U32
        case .PackedU64: return .U64
        case .PackedF32: return .F32
        default:         return .F64
        }
    }

    // Reads a numeric array: a packed kind-14 node, or the legacy kind-9 form.
    private mtd readNumericArray(field: const *FastField, array: *Array!{u8}, pos: *u64, end: u64, nodeKind: u8) fail
    {
        let element = unwrap field.element
        let size    = .elementSize(field.kind)
        if nodeKind == 14
        {
            if pos[] >= end
            {
                fail SerializationError{"TagBin v2 value is truncated"}
            }

            let subtype = .input.buffer[pos[]]
            pos[] += 1
            let count = try .varint(pos, end)
            if not count or count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 packed array count is invalid"}
            }

            var expected = Serialization.TagBin2.PackedSigned
            switch field.kind
            {
            case .PackedU16, .PackedU32, .PackedU64: expected = Serialization.TagBin2.PackedUnsigned
            case .PackedF32:                         expected = Serialization.TagBin2.PackedFloat32
            case .PackedF64:                         expected = Serialization.TagBin2.PackedFloat64
            default:                                 break
            }

            if subtype != expected
            {
                fail SerializationError{"TagBin v2 packed array subtype does not match the schema"}
            }

            if .valueNodes > Serialization.TagBin2.MaxNodes or
               count > Serialization.TagBin2.MaxNodes - .valueNodes
            {
                fail SerializationError{"TagBin v2 node count exceeds the limit"}
            }

            let remaining = end - pos[]
            if expected == Serialization.TagBin2.PackedFloat32 or expected == Serialization.TagBin2.PackedFloat64
            {
                if count > remaining / size or count * size != remaining
                {
                    fail SerializationError{"TagBin v2 packed floating-point array length is invalid"}
                }
            }

            try .chargeElements(count, size)
            Reflection.clearDynamicArray(array, element)
            Reflection.reserveDynamicArray(array, element, count)
            var values = unwrap array.buffer
            if expected == Serialization.TagBin2.PackedFloat32 or expected == Serialization.TagBin2.PackedFloat64
            {
                Memory.copy(values, .input.buffer + pos[], remaining)
                pos[] += remaining
            }
            else if field.kind == .PackedS32
            {
                let source = .input
                var cursor = pos[]
                var out    = cast([*]s32, values)
                for count
                {
                    // Canonical ZigZag varint of at most five bytes, decoded in u32.
                    if cursor >= end
                    {
                        fail SerializationError{"TagBin v2 varint is truncated"}
                    }

                    var byte = source.buffer[cursor]
                    cursor += 1
                    var encoded = cast(u32, byte & 0x7F)
                    if byte >= 0x80
                    {
                        var shift = 7_u32
                        while true
                        {
                            if cursor >= end
                            {
                                fail SerializationError{"TagBin v2 varint is truncated"}
                            }

                            byte = source.buffer[cursor]
                            cursor += 1
                            if shift == 28 and byte > 0x0F
                            {
                                fail SerializationError{"TagBin v2 packed s32 varint exceeds u32"}
                            }

                            encoded |= cast(u32, byte & 0x7F) << shift
                            if byte < 0x80
                            {
                                if not byte
                                {
                                    fail SerializationError{"TagBin v2 contains a noncanonical varint"}
                                }

                                break
                            }

                            shift += 7
                            if shift > 28
                            {
                                fail SerializationError{"TagBin v2 packed s32 varint is too long"}
                            }
                        }
                    }

                    out[] = cast(s32, encoded >> 1) ^ -cast(s32, encoded & 1)
                    out   += 1
                }

                pos[] = cursor
            }
            else
            {
                let scalar = .scalarOf(field.kind)
                var out    = values
                for count
                {
                    try .storeScalar(scalar, out, pos, end, expected == Serialization.TagBin2.PackedSigned ? 3 : 4, false)
                    out += size
                }
            }

            if pos[] != end
            {
                fail SerializationError{"TagBin v2 packed array payload contains trailing bytes"}
            }

            array.count = count
            .valueNodes += count
            return
        }

        if nodeKind != 9
        {
            fail SerializationError{"TagBin v2 sequence value has an unsupported kind"}
        }

        let count = try .varint(pos, end)
        if count > Serialization.TagBin2.MaxItems
        {
            fail SerializationError{"TagBin v2 array count exceeds the item limit"}
        }

        try .chargeElements(count, size)
        Reflection.clearDynamicArray(array, element)
        Reflection.reserveDynamicArray(array, element, count)
        let scalar = .scalarOf(field.kind)
        var out    = unwrap array.buffer
        for count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, &itemKind)
            try .storeScalar(scalar, out, pos, itemEnd, itemKind, true)
            if pos[] != itemEnd
            {
                fail SerializationError{"TagBin v2 array element contains trailing bytes"}
            }

            out         += size
            array.count += 1
        }
    }

    // Reads an array of booleans or of strings: a packed kind-14 node, or the legacy kind-9 form.
    private mtd readBoolOrTextArray(field: const *FastField, array: *Array!{u8}, pos: *u64, end: u64, nodeKind: u8) fail
    {
        let element  = unwrap field.element
        let isText   = field.kind == .PackedText
        if nodeKind != 14 and nodeKind != 9
        {
            fail SerializationError{"TagBin v2 sequence value has an unsupported kind"}
        }

        var count: u64
        if nodeKind == 14
        {
            if pos[] >= end
            {
                fail SerializationError{"TagBin v2 value is truncated"}
            }

            let subtype = .input.buffer[pos[]]
            pos[] += 1
            count = try .varint(pos, end)
            if not count or count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 packed array count is invalid"}
            }

            let expected = isText ? Serialization.TagBin2.PackedText : Serialization.TagBin2.PackedBool
            if subtype != expected
            {
                fail SerializationError{"TagBin v2 packed array subtype does not match the schema"}
            }

            if .valueNodes > Serialization.TagBin2.MaxNodes or
               count > Serialization.TagBin2.MaxNodes - .valueNodes
            {
                fail SerializationError{"TagBin v2 node count exceeds the limit"}
            }

            if not isText
            {
                let byteCount = (count + 7) / 8
                if end - pos[] != byteCount
                {
                    fail SerializationError{"TagBin v2 packed boolean array length is invalid"}
                }

                if count % 8
                {
                    let lastByte  = .input.buffer[end - 1]
                    let validBits = cast(u8, (1_u32 << cast(u32, count % 8)) - 1)
                    if lastByte & (0xFF_u8 ^ validBits)
                    {
                        fail SerializationError{"TagBin v2 packed boolean padding bits are nonzero"}
                    }
                }
            }
        }
        else
        {
            count = try .varint(pos, end)
            if count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 array count exceeds the item limit"}
            }
        }

        try .chargeElements(count, element.sizeof)
        Reflection.clearDynamicArray(array, element)
        Reflection.reserveDynamicArray(array, element, count)
        if nodeKind == 14 and not isText
        {
            let bits = .input.buffer + pos[]
            let out  = unwrap cast([*]u8?, array.buffer)
            for index in count
            {
                out[index] = (bits[index / 8] >> cast(u32, index % 8)) & 1
            }

            array.count = count
            pos[]       = end
            .valueNodes += count
            return
        }

        let initialize = Reflection.canDefaultInit(element)
        for count
        {
            if nodeKind == 14
            {
                let length = try .varint(pos, end)
                if length > Serialization.TagBin2.MaxStringBytes or length > end - pos[]
                {
                    fail SerializationError{"TagBin v2 packed text length is invalid"}
                }

                let slot = Reflection.appendDynamicArrayElement(array, element, initialize)
                try .readText(cast(*String, slot), pos, pos[] + length, 7)
                continue
            }

            var itemKind: u8
            let itemEnd = try .header(pos, end, &itemKind)
            let slot    = Reflection.appendDynamicArrayElement(array, element, initialize)
            if isText
            {
                try .readText(cast(*String, slot), pos, itemEnd, itemKind)
            }
            else
            {
                if (itemKind != 1 and itemKind != 2) or pos[] != itemEnd
                {
                    fail SerializationError{"TagBin v2 boolean payload is invalid"}
                }

                cast(*bool, slot)[] = itemKind == 2
            }
        }

        if nodeKind == 14
        {
            .valueNodes += count
        }
    }

    private mtd readBytes(field: const *FastField, array: *Array!{u8}, pos: *u64, end: u64, nodeKind: u8) fail
    {
        let element = unwrap field.element
        if nodeKind == 8
        {
            let count = end - pos[]
            if count > Serialization.TagBin2.MaxValueBytes
            {
                fail SerializationError{"TagBin v2 byte value exceeds the value limit"}
            }

            try .chargeElements(count, 1)
            Reflection.reserveDynamicArray(array, element, count)
            if count
            {
                Memory.copy(unwrap array.buffer, .input.buffer + pos[], count)
            }

            array.count = count
            pos[]       = end
            return
        }

        if nodeKind != 9
        {
            fail SerializationError{"TagBin v2 sequence value has an unsupported kind"}
        }

        let count = try .varint(pos, end)
        if count > Serialization.TagBin2.MaxItems
        {
            fail SerializationError{"TagBin v2 array count exceeds the item limit"}
        }

        try .chargeElements(count, 1)
        Reflection.clearDynamicArray(array, element)
        Reflection.reserveDynamicArray(array, element, count)
        var out = unwrap array.buffer
        for count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, &itemKind)
            try .storeScalar(.U8, out, pos, itemEnd, itemKind, true)
            if pos[] != itemEnd
            {
                fail SerializationError{"TagBin v2 array element contains trailing bytes"}
            }

            out         += 1
            array.count += 1
        }
    }

    private mtd readText(destination: *String, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind == 0
        {
            if pos[] != end
            {
                fail SerializationError{"TagBin v2 null payload must be empty"}
            }

            Swag.drop(destination, 1)
            destination[] = #nodrop String{}
            return
        }

        if nodeKind != 7
        {
            fail SerializationError{"TagBin v2 text has the wrong kind"}
        }

        let count = end - pos[]
        if count > Serialization.TagBin2.MaxStringBytes
        {
            fail SerializationError{"TagBin v2 text exceeds the string limit"}
        }

        let bytes = Swag.makeSlice(.input.buffer + pos[], count)
        if not Utf8.isValid(bytes)
        {
            fail SerializationError{"TagBin v2 text is invalid UTF-8"}
        }

        try .charge(count)
        var decoded = String.from(cast(string, bytes))
        Swag.drop(destination, 1)
        destination[] = #nodrop #move decoded
        pos[]         = end
    }

    // Reads one field value whose bytes are exactly `[pos, fieldEnd)`.
    private mtd readField(field: const *FastField, destination: [*]u8, pos: *u64, fieldEnd: u64, depth: u64) fail
    {
        var nodeKind: u8
        let end = try .header(pos, fieldEnd, &nodeKind)
        switch field.kind
        {
        case .Bool:
            if (nodeKind != 1 and nodeKind != 2) or pos[] != end
            {
                fail SerializationError{"TagBin v2 boolean payload is invalid"}
            }

            cast(*bool, destination)[] = nodeKind == 2

        case .S8, .S16, .S32, .S64, .U8, .U16, .U32, .U64, .F32, .F64:
            try .storeScalar(field.kind, destination, pos, end, nodeKind, true)
            if field.enumType and not Reflection.hasDeclaredValue(field.enumType, destination)
            {
                fail SerializationError{"serialized value is not a member of the requested enum"}
            }

        case .Text:
            try .readText(cast(*String, destination), pos, end, nodeKind)

        case .Bytes:
            try .readBytes(field, cast(*Array!{u8}, destination), pos, end, nodeKind)

        case .PackedS8, .PackedS16, .PackedS32, .PackedS64,
             .PackedU16, .PackedU32, .PackedU64, .PackedF32, .PackedF64:
            try .readNumericArray(field, cast(*Array!{u8}, destination), pos, end, nodeKind)

        case .PackedBool, .PackedText:
            try .readBoolOrTextArray(field, cast(*Array!{u8}, destination), pos, end, nodeKind)

        case .Record:
            try .readRecordNode(unwrap field.record, destination, pos, end, nodeKind, depth + 1)

        case .RecordArray:
            if nodeKind != 9
            {
                fail SerializationError{"TagBin v2 sequence value has an unsupported kind"}
            }

            let count = try .varint(pos, end)
            if count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 array count exceeds the item limit"}
            }

            let nested  = unwrap field.record
            let element = unwrap field.element
            let array   = cast(*Array!{u8}, destination)
            try .chargeElements(count, element.sizeof)
            Reflection.clearDynamicArray(array, element)
            Reflection.reserveDynamicArray(array, element, count)
            let initialize = Reflection.canDefaultInit(element)
            for count
            {
                var itemKind: u8
                let itemEnd = try .header(pos, end, &itemKind)
                let slot    = cast([*]u8, Reflection.appendDynamicArrayElement(array, element, initialize))
                try .readRecordNode(nested, slot, pos, itemEnd, itemKind, depth + 1)
            }
        }

        if pos[] != end or end != fieldEnd
        {
            fail SerializationError{"TagBin v2 field contains trailing value bytes"}
        }
    }

    // Reads a nested record node: type ID, version, then the record body.
    private mtd readRecordNode(record: const *FastRecord, destination: [*]u8, pos: *u64, end: u64,
                               nodeKind: u8, depth: u64) fail
    {
        if nodeKind != 11 or end - pos[] < 16
        {
            fail SerializationError{"TagBin v2 struct value is not a record"}
        }

        if not Slice.equals(Swag.makeSlice(.input.buffer + pos[], 16), record.typeId.bytes)
        {
            fail SerializationError{"TagBin v2 record type ID does not match the requested schema"}
        }

        pos[] += 16
        let version = try .varint(pos, end)
        if version > Swag.U32.Max
        {
            fail SerializationError{"TagBin v2 record type ID does not match the requested schema"}
        }

        try .readBody(record, destination, pos, end, depth)
    }

    // Reads the field count and field entries of a record body ending at `end`.
    private mtd readBody(record: const *FastRecord, destination: [*]u8, pos: *u64, end: u64, depth: u64) fail
    {
        // Entries kept from an earlier decode are replaced; owned string views stay alive.
        var sidecar: *Array!{Serialization.UnknownField}?
        if record.hasSidecar
        {
            let list = cast(*Array!{Serialization.UnknownField}, destination + record.sidecarOffset)
            sidecar = list
            var oldIndex = 0_u64
            while oldIndex < list.count
            {
                if not list[oldIndex].ownsStringView
                {
                    list.removeAtOrdered(oldIndex)
                    continue
                }

                oldIndex += 1
            }
        }

        let count = try .varint(pos, end)

        // A field needs a one-byte ID, a one-byte frame length, and a two-byte value.
        if count > Serialization.TagBin2.MaxItems or count > (end - pos[]) / 4
        {
            fail SerializationError{"TagBin v2 record count or framing is invalid"}
        }

        if .fieldNodeCount > Serialization.TagBin2.MaxNodes or
           count > Serialization.TagBin2.MaxNodes - .fieldNodeCount
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        .fieldNodeCount += count
        let fields  = record.fields.storage()
        var cursor  = 0_u64
        var previous = 0_u64
        for count
        {
            let id     = try .varint(pos, end)
            let length = try .varint(pos, end)
            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > Serialization.TagBin2.MaxValueBytes or
               length > end - pos[]
            {
                fail SerializationError{"TagBin v2 record field framing is invalid"}
            }

            previous = id
            let fieldEnd = pos[] + length
            while cursor < record.fields.count and fields[cursor].id < id
            {
                cursor += 1
            }

            if cursor < record.fields.count and fields[cursor].id == id
            {
                let field = fields + cursor
                try .readField(field, destination + field.offset, pos, fieldEnd, depth)
                cursor += 1
            }
            else
            {
                // Unknown fields are skipped, but they must still be well-formed values.
                let raw   = Swag.makeSlice(.input.buffer + pos[], length)
                var value = try Serialization.TagBin2.decodeValueBytesWithSharedBudget(raw, &.valueNodes,
                                                                                       &.allocationBytes, depth)
                if sidecar
                {
                    try .charge(#typeof(Serialization.UnknownField).sizeof)
                    sidecar.add({id: cast(u32, id), value: #move value})
                }
            }

            pos[] = fieldEnd
        }

        if pos[] != end
        {
            fail SerializationError{"TagBin v2 record payload contains trailing bytes"}
        }
    }

    // Decodes a complete document into `destination`, a record of the type `root` describes.
    mtd decode(root: const *FastRecord, destination: [*]u8) fail
    {
        let input = .input
        if input.count < Serialization.TagBin2.HeaderSize or
           input.count > Serialization.TagBin2.MaxDocumentBytes
        {
            fail SerializationError{"TagBin v2 document length is invalid"}
        }

        if not Slice.equals(input[until 8], "SWAGTB2\0")
        {
            fail SerializationError{"TagBin v2 magic is invalid"}
        }

        var header = ByteStream.openRead(input)
        header.advance(8)
        let major = try header.readLittleEndian!{u16}()
        discard try header.readLittleEndian!{u16}()
        let flags = try header.readLittleEndian!{u32}()
        if major != 2 or flags
        {
            fail SerializationError{"TagBin v2 version or flags are unsupported"}
        }

        var typeId: Guid128
        Memory.copy(&typeId.bytes, input.buffer + 16, 16)
        if typeId.isNull()
        {
            fail SerializationError{"TagBin v2 root type ID cannot be null"}
        }

        header.advance(16)
        discard try header.readLittleEndian!{u32}()
        let payloadLength = try header.readLittleEndian!{u64}()
        let checksum      = try header.readLittleEndian!{u32}()
        if payloadLength != input.count - Serialization.TagBin2.HeaderSize
        {
            fail SerializationError{"TagBin v2 payload length does not match the document"}
        }

        if Hash.crc32c(input[Serialization.TagBin2.HeaderSize to]) != checksum
        {
            fail SerializationError{"TagBin v2 payload checksum does not match"}
        }

        if typeId != root.typeId
        {
            fail SerializationError{"TagBin v2 root type ID does not match the requested schema"}
        }

        var pos = Serialization.TagBin2.HeaderSize
        try .readBody(root, destination, &pos, input.count, 0)
    }
}
