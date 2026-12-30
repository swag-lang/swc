#global namespace Serialization
#global namespace TagBin
#global public

using Swag, Core.Errors

// Reads a TagBin document straight into a reflected record, following a pre-resolved
// [[FastRecord]] plan. It enforces the same framing, canonical-varint, ordering, UTF-8, and
// resource-limit rules as the general reader, and validates unknown fields the same way.
#[Swag.NoDoc]
struct FastReader
{
    input:           [..] const u8
    valueNodes:      u64
    fieldNodeCount:  u64
    allocationBytes: u64
}

impl FastReader
{
    private mtd charge(bytes: u64) fail
    {
        try chargeDecodedAllocationBudget(ref .allocationBytes, bytes)
    }

    private mtd chargeElements(count, elementSize: u64) fail
    {
        if elementSize and count > Swag.U64.Max / elementSize
        {
            fail SerializationError{"TagBin decoded allocation budget exceeded"}
        }

        try .charge(count * elementSize)
    }

    // Reads a varint that must end before `end`.
    #[Swag.Inline]
    private mtd varint(pos: *u64, end: u64)->u64 fail
        => try readVarint(Swag.makeSlice(.input.buffer, end), pos)

    // Reads a value header and returns the offset just past its payload.
    #[Inline]
    private mtd header(pos: *u64, end: u64, kind: *u8)->u64 fail
    {
        if deref pos >= end
        {
            fail SerializationError{"TagBin value is truncated"}
        }

        let buffer = .input.buffer
        deref kind = buffer[deref pos]
        deref pos  += 1

        // Most value payloads are shorter than 128 bytes: a one-byte length needs no varint call.
        var length: u64
        if deref pos < end and buffer[deref pos] < 0x80
        {
            length    = buffer[deref pos]
            deref pos += 1
        }
        else
        {
            length = try .varint(pos, end)
        }

        if length > MaxValueBytes or length > end - deref pos
        {
            fail SerializationError{"TagBin value length is invalid"}
        }

        .valueNodes += 1
        if .valueNodes > MaxNodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        return deref pos + length
    }

    // Reads the element count of a kind-9 sequence.
    private mtd itemCount(pos: *u64, end: u64)->u64 fail
    {
        let count = try .varint(pos, end)
        if count > MaxItems
        {
            fail SerializationError{"TagBin array count exceeds the item limit"}
        }

        return count
    }

    // Reads the subtype and the element count of a packed array, and charges its elements to the
    // node limit.
    private mtd packedCount(pos: *u64, end: u64, expected: u8)->u64 fail
    {
        if deref pos >= end
        {
            fail SerializationError{"TagBin value is truncated"}
        }

        let subtype = .input.buffer[deref pos]
        deref pos += 1
        let count = try .varint(pos, end)
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin packed array count is invalid"}
        }

        if subtype != expected
        {
            fail SerializationError{"TagBin packed array subtype does not match the schema"}
        }

        .valueNodes += count
        if .valueNodes > MaxNodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        return count
    }

    private mtd signed(pos: *u64, end: u64, kind: u8, exact: bool)->s64 fail
    {
        if kind != 3
        {
            fail SerializationError{"TagBin signed value has the wrong kind"}
        }

        let encoded = try .varint(pos, end)
        if exact and deref pos != end
        {
            fail SerializationError{"TagBin integer payload has trailing bytes"}
        }

        return unzigzag(encoded)
    }

    private mtd unsigned(pos: *u64, end: u64, kind: u8, exact: bool)->u64 fail
    {
        if kind != 4
        {
            fail SerializationError{"TagBin unsigned value has the wrong kind"}
        }

        let decoded = try .varint(pos, end)
        if exact and deref pos != end
        {
            fail SerializationError{"TagBin integer payload has trailing bytes"}
        }

        return decoded
    }

    // Stores one numeric element of a scalar kind at `destination`, range-checked.
    private mtd storeScalar(kind: FastKind, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8, exact: bool) fail
    {
        switch kind
        {
        case .S8, .PackedS8:
            deref cast(*s8, destination) = try narrow!{s8}(try .signed(pos, end, nodeKind, exact))

        case .S16, .PackedS16:
            deref cast(*s16, destination) = try narrow!{s16}(try .signed(pos, end, nodeKind, exact))

        case .S32, .PackedS32:
            deref cast(*s32, destination) = try narrow!{s32}(try .signed(pos, end, nodeKind, exact))

        case .S64, .PackedS64:
            deref cast(*s64, destination) = try narrow!{s64}(try .signed(pos, end, nodeKind, exact))

        case .U8, .PackedU8:
            deref cast(*u8, destination) = try narrow!{u8}(try .unsigned(pos, end, nodeKind, exact))

        case .U16, .PackedU16:
            deref cast(*u16, destination) = try narrow!{u16}(try .unsigned(pos, end, nodeKind, exact))

        case .U32, .PackedU32:
            deref cast(*u32, destination) = try narrow!{u32}(try .unsigned(pos, end, nodeKind, exact))

        case .U64, .PackedU64:
            deref cast(*u64, destination) = try narrow!{u64}(try .unsigned(pos, end, nodeKind, exact))

        case .F32, .PackedF32:
            if nodeKind != 5 or end - deref pos != 4
            {
                fail SerializationError{"TagBin binary32 payload must contain four bytes"}
            }

            Memory.copy(destination, .input.buffer + deref pos, 4)
            deref pos += 4

        case .F64, .PackedF64:
            if nodeKind != 6 or end - deref pos != 8
            {
                fail SerializationError{"TagBin binary64 payload must contain eight bytes"}
            }

            Memory.copy(destination, .input.buffer + deref pos, 8)
            deref pos += 8

        default:
            fail SerializationError{"TagBin native type is unsupported"}
        }
    }

    // Prepares an array field to receive `count` elements and returns its first element. A static
    // array is filled in place and must have exactly its schema count.
    private mtd openArray(field: *const FastField, destination: [*]u8, count, size: u64)->[*]u8 fail
    {
        if field.fixedCount
        {
            if count != field.fixedCount
            {
                fail SerializationError{"TagBin static array count does not match its schema"}
            }

            return destination
        }

        try .chargeElements(count, size)
        let element = unwrap field.element
        let array   = cast(*Array!{u8}, destination)
        Reflection.clearDynamicArray(array, element)
        Reflection.reserveDynamicArray(array, element, count)
        return cast(maybe [*]u8, array.buffer) orelse destination
    }

    // Records how many elements a dynamic array field now holds.
    private func closeArray(field: *const FastField, destination: [*]u8, count: u64)
    {
        if not field.fixedCount
        {
            cast(*Array!{u8}, destination).count = count
        }
    }

    // Returns the slot of element `index`: in place for a static array, appended for a dynamic one.
    private func arraySlot(field: *const FastField, destination, first: [*]u8, index: u64, initialize: bool)->[*]u8
    {
        let element = unwrap field.element
        if field.fixedCount
        {
            return first + index * element.sizeof
        }

        return cast([*]u8, Reflection.appendDynamicArrayElement(destination, element, initialize))
    }

    // Checks decoded array elements that carry a closed enum or rune constraint.
    private func checkElements(field: *const FastField, values: [*]u8, count: u64) fail
    {
        if field.enumType
        {
            let size = (unwrap field.element).sizeof
            for index in count
            {
                if not Reflection.hasDeclaredValue(field.enumType, values + index * size)
                {
                    fail SerializationError{"serialized value is not a member of the requested enum"}
                }
            }
        }

        if field.isRune
        {
            let runes = cast([*]u32, values)
            for index in count
            {
                if not Utf8.isValidRune(cast(rune, runes[index]))
                {
                    fail SerializationError{"TagBin rune is not a Unicode scalar value"}
                }
            }
        }
    }

    // Gives each element of a closed enum array that holds a value its type does not declare the
    // default one. A read that fails leaves its elements in the value of the caller.
    private func repairEnumElements(field: *const FastField, destination: [*]u8)
    {
        if not field.enumType
        {
            return
        }

        let array  = cast(*Array!{u8}, destination)
        let values = field.fixedCount ? destination : cast(maybe [*]u8, array.buffer) orelse destination
        let count  = field.fixedCount ? field.fixedCount : array.count
        let size   = (unwrap field.element).sizeof
        for index in count
        {
            if not Reflection.hasDeclaredValue(field.enumType, values + index * size)
            {
                Memory.defaultInit(values + index * size, field.enumType)
            }
        }
    }

    // Reads a numeric array: a packed kind-14 node, or the legacy kind-9 form.
    private mtd readNumericArray(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
    {
        defer #fail .repairEnumElements(field, destination)
        let size = (unwrap field.element).sizeof
        if nodeKind == 14
        {
            let expected  = packedSubtype(field.element)
            let count     = try .packedCount(pos, end, expected)
            let isFloat   = expected == PackedFloat32 or expected == PackedFloat64
            let remaining = end - deref pos
            if isFloat and count * size != remaining
            {
                fail SerializationError{"TagBin packed floating-point array length is invalid"}
            }

            let values = try .openArray(field, destination, count, size)
            if isFloat
            {
                Memory.copy(values, .input.buffer + deref pos, remaining)
                deref pos += remaining
            }
            else if field.kind == .PackedS32
            {
                try readPackedS32(Swag.makeSlice(.input.buffer, end), pos, Swag.makeSlice(cast([*] s32, values), count))
            }
            else
            {
                var out = values
                for _ in count
                {
                    try .storeScalar(field.kind, out, pos, end, expected == PackedSigned ? 3 : 4, false)
                    out += size
                }
            }

            if deref pos != end
            {
                fail SerializationError{"TagBin packed array payload contains trailing bytes"}
            }

            .closeArray(field, destination, count)
            try .checkElements(field, values, count)
            return
        }

        if nodeKind != 9
        {
            fail SerializationError{"TagBin sequence value has an unsupported kind"}
        }

        let count = try .itemCount(pos, end)
        let first = try .openArray(field, destination, count, size)
        var out   = first
        for index in count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, ref itemKind)
            try .storeScalar(field.kind, out, pos, itemEnd, itemKind, true)
            if deref pos != itemEnd
            {
                fail SerializationError{"TagBin array element contains trailing bytes"}
            }

            out += size
            .closeArray(field, destination, index + 1)
        }

        try .checkElements(field, first, count)
    }

    // Reads an array of booleans: packed bits, or a sequence of boolean nodes.
    private mtd readBoolArray(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind == 14
        {
            let count = try .packedCount(pos, end, PackedBool)
            if end - deref pos != (count + 7) / 8
            {
                fail SerializationError{"TagBin packed boolean array length is invalid"}
            }

            let usedBits = cast(u32, count % 8)
            if usedBits and .input.buffer[end - 1] >> usedBits != 0
            {
                fail SerializationError{"TagBin packed boolean padding bits are nonzero"}
            }

            let values = try .openArray(field, destination, count, 1)
            let bits   = .input.buffer + deref pos
            for index in count
            {
                values[index] = (bits[index / 8] >> cast(u32, index % 8)) & 1
            }

            .closeArray(field, destination, count)
            deref pos = end
            return
        }

        if nodeKind != 9
        {
            fail SerializationError{"TagBin sequence value has an unsupported kind"}
        }

        let count  = try .itemCount(pos, end)
        let values = try .openArray(field, destination, count, 1)
        for index in count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, ref itemKind)
            if (itemKind != 1 and itemKind != 2) or deref pos != itemEnd
            {
                fail SerializationError{"TagBin boolean payload is invalid"}
            }

            values[index] = itemKind - 1
            .closeArray(field, destination, index + 1)
        }
    }

    // Reads an array of strings: packed lengths and bytes, or a sequence of text nodes.
    private mtd readTextArray(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind != 14 and nodeKind != 9
        {
            fail SerializationError{"TagBin sequence value has an unsupported kind"}
        }

        let isPacked   = nodeKind == 14
        let element    = unwrap field.element
        let count      = isPacked ? try .packedCount(pos, end, PackedText) : try .itemCount(pos, end)
        let first      = try .openArray(field, destination, count, element.sizeof)
        let initialize = Reflection.canDefaultInit(element)
        for index in count
        {
            var itemKind = 7_u8
            var itemEnd: u64
            if isPacked
            {
                let length = try .varint(pos, end)
                if length > MaxStringBytes or length > end - deref pos
                {
                    fail SerializationError{"TagBin packed text length is invalid"}
                }

                itemEnd = deref pos + length
            }
            else
            {
                itemEnd = try .header(pos, end, ref itemKind)
            }

            let slot = .arraySlot(field, destination, first, index, initialize)
            try .readText(cast(*String, slot), pos, itemEnd, itemKind)
        }
    }

    private mtd readBytes(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind == 8
        {
            let count = end - deref pos
            if count > MaxValueBytes
            {
                fail SerializationError{"TagBin byte value exceeds the value limit"}
            }

            let out = try .openArray(field, destination, count, 1)
            if count
            {
                Memory.copy(out, .input.buffer + deref pos, count)
            }

            .closeArray(field, destination, count)
            deref pos = end
            return
        }

        if nodeKind != 9
        {
            fail SerializationError{"TagBin sequence value has an unsupported kind"}
        }

        let count = try .itemCount(pos, end)
        var out   = try .openArray(field, destination, count, 1)
        for index in count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, ref itemKind)
            try .storeScalar(.U8, out, pos, itemEnd, itemKind, true)
            if deref pos != itemEnd
            {
                fail SerializationError{"TagBin array element contains trailing bytes"}
            }

            out += 1
            .closeArray(field, destination, index + 1)
        }
    }

    // Returns the text held by the bytes from `start` to `end`, checked against the format limits.
    private mtd textPayload(start, end: u64)->string fail
    {
        let bytes = Swag.makeSlice(.input.buffer + start, end - start)
        if bytes.count > MaxStringBytes
        {
            fail SerializationError{"TagBin text exceeds the string limit"}
        }

        if not fastIsValidText(bytes)
        {
            fail SerializationError{"TagBin text is invalid UTF-8"}
        }

        return cast(string, bytes)
    }

    private mtd readText(destination: *String, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind == 0
        {
            if deref pos != end
            {
                fail SerializationError{"TagBin null payload must be empty"}
            }

            Swag.drop(destination, 1)
            deref destination = #nodrop String{}
            return
        }

        if nodeKind != 7
        {
            fail SerializationError{"TagBin text has the wrong kind"}
        }

        let text = try .textPayload(deref pos, end)
        try .charge(text.count)
        var decoded = String.from(text)
        Swag.drop(destination, 1)
        deref destination = #nodrop #move decoded
        deref pos         = end
    }

    // Reads a borrowed `string` or `maybe string` field. Its text is owned by a sidecar entry, and the
    // owners an earlier decode left for the same field are released once the view is replaced.
    private mtd readBorrowedText(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8, sidecar: maybe *Array!{Serialization.UnknownField}) fail
    {
        if nodeKind == 0
        {
            if not field.nullable or deref pos != end
            {
                fail SerializationError{"TagBin null is not valid for this borrowed string field"}
            }

            try storeBorrowedText(destination, sidecar, field.id, null)
            return
        }

        if nodeKind != 7
        {
            fail SerializationError{"TagBin borrowed string has a non-text value"}
        }

        let text = try .textPayload(deref pos, end)
        try .charge(text.count)
        try .charge(#typeof(Serialization.UnknownField).sizeof)
        try storeBorrowedText(destination, sidecar, field.id, text)
        deref pos = end
    }

    // Reads one field value whose bytes are exactly `[pos, fieldEnd)`.
    private mtd readField(field: *const FastField, destination: [*]u8, pos: *u64, fieldEnd: u64, depth: u64, sidecar: maybe *Array!{Serialization.UnknownField}) fail
    {
        let nodeStart = deref pos
        var nodeKind: u8
        let end       = try .header(pos, fieldEnd, ref nodeKind)
        switch field.kind
        {
        case .ValueNode:
            deref pos = nodeStart
            try .readValueNode(field, destination, pos, fieldEnd, depth)

        case .Bool:
            if (nodeKind != 1 and nodeKind != 2) or deref pos != end
            {
                fail SerializationError{"TagBin boolean payload is invalid"}
            }

            deref cast(*bool, destination) = nodeKind == 2

        case .S8, .S16, .S32, .S64, .U8, .U16, .U32, .U64, .F32, .F64:
            try .storeScalar(field.kind, destination, pos, end, nodeKind, true)
            if field.enumType and not Reflection.hasDeclaredValue(field.enumType, destination)
            {
                Memory.defaultInit(destination, field.enumType)
                fail SerializationError{"serialized value is not a member of the requested enum"}
            }

            if field.isRune and not Utf8.isValidRune(cast(rune, deref cast(*u32, destination)))
            {
                fail SerializationError{"TagBin rune is not a Unicode scalar value"}
            }

        case .Text:
            try .readText(cast(*String, destination), pos, end, nodeKind)

        case .BorrowedText:
            try .readBorrowedText(field, destination, pos, end, nodeKind, sidecar)

        case .Bytes:
            try .readBytes(field, destination, pos, end, nodeKind)

        case .PackedS8, .PackedS16, .PackedS32, .PackedS64, .PackedU8,
             .PackedU16, .PackedU32, .PackedU64, .PackedF32, .PackedF64:
            try .readNumericArray(field, destination, pos, end, nodeKind)

        case .PackedBool:
            try .readBoolArray(field, destination, pos, end, nodeKind)

        case .PackedText:
            try .readTextArray(field, destination, pos, end, nodeKind)

        case .Record:
            try .readRecordNode(unwrap field.record, destination, pos, end, nodeKind, depth + 1)

        case .RecordArray:
            if nodeKind != 9
            {
                fail SerializationError{"TagBin sequence value has an unsupported kind"}
            }

            let count      = try .itemCount(pos, end)
            let nested     = unwrap field.record
            let element    = unwrap field.element
            let first      = try .openArray(field, destination, count, element.sizeof)
            let initialize = Reflection.canDefaultInit(element)
            let cleared    = field.zeroInit and not field.fixedCount
            let array      = cast(*Array!{u8}, destination)
            for index in count
            {
                var itemKind: u8
                let itemEnd = try .header(pos, end, ref itemKind)
                var slot:     [*]u8
                if cleared
                {
                    // The storage is reserved: clear the slot and count it before reading into it.
                    slot = first + index * element.sizeof
                    Memory.clear(slot, element.sizeof)
                    array.count = index + 1
                }
                else
                {
                    slot = .arraySlot(field, destination, first, index, initialize)
                }

                try .readRecordNode(nested, slot, pos, itemEnd, itemKind, depth + 1)
            }
        }

        if deref pos != end or end != fieldEnd
        {
            fail SerializationError{"TagBin field contains trailing value bytes"}
        }
    }

    // Reads a nested record node: type ID, version, then the record body.
    private mtd readRecordNode(record: *const FastRecord, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8, depth: u64) fail
    {
        if nodeKind != 11 or end - deref pos < 16
        {
            fail SerializationError{"TagBin struct value is not a record"}
        }

        if readTypeId(.input[deref pos until end]) != record.typeId
        {
            fail SerializationError{"TagBin record type ID does not match the requested schema"}
        }

        deref pos += 16
        let version = try .varint(pos, end)
        if version > Swag.U32.Max
        {
            fail SerializationError{"TagBin record type ID does not match the requested schema"}
        }

        try .readBody(record, destination, pos, end, depth)
    }

    // Validates an unknown field and keeps it in the sidecar when the record has one. It lives out
    // of the field loop so that the loop does not carry the decoded value's storage.
    private mtd readUnknown(id: u32, start, length, depth: u64, sidecar: maybe *Array!{Serialization.UnknownField}) fail
    {
        // Unknown fields are skipped, but they must still be well-formed values.
        let raw   = Swag.makeSlice(.input.buffer + start, length)
        var value = try decodeValueBytesWithSharedBudget(raw, ref .valueNodes, ref .allocationBytes, depth)
        if sidecar
        {
            try .charge(#typeof(Serialization.UnknownField).sizeof)
            sidecar.add(Serialization.UnknownField{id: id, value: #move value})
        }
    }

    // Reads a tuple field through the generic `Value` reader and its typed conversion.
    private mtd readValueNode(field: *const FastField, destination: [*]u8, pos: *u64, fieldEnd, depth: u64) fail
    {
        let raw   = Swag.makeSlice(.input.buffer + deref pos, fieldEnd - deref pos)
        let value = try decodeValueBytesWithSharedBudget(raw, ref .valueNodes, ref .allocationBytes, depth + 1)
        deref pos = fieldEnd
        try decodeTypedValue(destination, field.element, ref value, depth + 1)
    }

    // Reads the field count and field entries of a record body ending at `end`.
    private mtd readBody(record: *const FastRecord, destination: [*]u8, pos: *u64, end: u64, depth: u64) fail
    {
        // Entries kept from an earlier decode are replaced; owned string views stay alive.
        var sidecar: maybe *Array!{Serialization.UnknownField}
        if record.hasSidecar
        {
            let list = cast(*Array!{Serialization.UnknownField}, destination + record.sidecarOffset)
            sidecar = list
            dropUnknownFields(list)
        }

        let count = try .varint(pos, end)

        // A field needs a one-byte ID, a one-byte frame length, and a two-byte value.
        if count > MaxItems or count > (end - deref pos) / 4
        {
            fail SerializationError{"TagBin record count or framing is invalid"}
        }

        if .fieldNodeCount > MaxNodes or
           count > MaxNodes - .fieldNodeCount
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        .fieldNodeCount += count
        let fields   = record.fields.storage()
        var cursor   = 0_u64
        var previous = 0_u64
        let buffer   = .input.buffer
        for _ in count
        {
            // A field ID and a frame length below 128 are one byte each: read both without a call.
            var id, length: u64
            let at = deref pos
            if end - at >= 2 and buffer[at] < 0x80 and buffer[at + 1] < 0x80
            {
                id        = buffer[at]
                length    = buffer[at + 1]
                deref pos = at + 2
            }
            else
            {
                id     = try .varint(pos, end)
                length = try .varint(pos, end)
            }

            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > MaxValueBytes or
               length > end - deref pos
            {
                fail SerializationError{"TagBin record field framing is invalid"}
            }

            previous = id
            let fieldEnd = deref pos + length
            while cursor < record.fields.count and fields[cursor].id < id
            {
                cursor += 1
            }

            if cursor < record.fields.count and fields[cursor].id == id
            {
                let field = fields + cursor
                try .readField(field, destination + field.offset, pos, fieldEnd, depth, sidecar)
                cursor += 1
            }
            else
            {
                try .readUnknown(cast(u32, id), deref pos, length, depth, sidecar)
            }

            deref pos = fieldEnd
        }

        if deref pos != end
        {
            fail SerializationError{"TagBin record payload contains trailing bytes"}
        }
    }

    // Decodes a complete document into `destination`, a record of the type `root` describes.
    mtd decode(root: *const FastRecord, destination: [*]u8) fail
        where ends destination
        where destination apart from me
    {
        let header = try readDocumentHeader(.input)
        if header.typeId != root.typeId
        {
            fail SerializationError{"TagBin root type ID does not match the requested schema"}
        }

        var pos = HeaderSize
        try .readBody(root, destination, ref pos, .input.count, 0)
    }
}
