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
    input:           [..] const u8
    valueNodes:      u64
    fieldNodeCount:  u64
    allocationBytes: u64
}

impl FastReader
{
    private mtd charge(bytes: u64) fail
    {
        try Serialization.TagBin2.chargeDecodedAllocationBudget(ref .allocationBytes, bytes)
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
        var index  = deref pos
        if index >= end
        {
            fail SerializationError{"TagBin v2 varint is truncated"}
        }

        let first = buffer[index]
        index += 1
        if first < 0x80
        {
            deref pos = index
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

                deref pos = index
                return value
            }

            shift += 7
        }

        fail SerializationError{"TagBin v2 varint is too long"}
    }

    // Reads a value header and returns the offset just past its payload.
    #[Inline]
    private mtd header(pos: *u64, end: u64, kind: *u8)->u64 fail
    {
        if deref pos >= end
        {
            fail SerializationError{"TagBin v2 value is truncated"}
        }

        let buffer = .input.buffer
        deref kind = buffer[deref pos]
        deref pos += 1

        // Most value payloads are shorter than 128 bytes: a one-byte length needs no varint call.
        var length: u64
        if deref pos < end and buffer[deref pos] < 0x80
        {
            length = buffer[deref pos]
            deref pos  += 1
        }
        else
        {
            length = try .varint(pos, end)
        }

        if length > Serialization.TagBin2.MaxValueBytes or length > end - deref pos
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        .valueNodes += 1
        if .valueNodes > Serialization.TagBin2.MaxNodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        return deref pos + length
    }

    private mtd signed(pos: *u64, end: u64, kind: u8, exact: bool)->s64 fail
    {
        if kind != 3
        {
            fail SerializationError{"TagBin v2 signed value has the wrong kind"}
        }

        let encoded = try .varint(pos, end)
        if exact and deref pos != end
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
        if exact and deref pos != end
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

            deref cast(*s8, destination) = cast(s8, value)

        case .S16, .PackedS16:
            let value = try .signed(pos, end, nodeKind, exact)
            if value < Swag.S16.Min or value > Swag.S16.Max
            {
                fail SerializationError{"TagBin v2 signed value does not fit s16"}
            }

            deref cast(*s16, destination) = cast(s16, value)

        case .S32, .PackedS32:
            let value = try .signed(pos, end, nodeKind, exact)
            if value < Swag.S32.Min or value > Swag.S32.Max
            {
                fail SerializationError{"TagBin v2 signed value does not fit s32"}
            }

            deref cast(*s32, destination) = cast(s32, value)

        case .S64, .PackedS64:
            deref cast(*s64, destination) = try .signed(pos, end, nodeKind, exact)

        case .U8, .PackedU8:
            let value = try .unsigned(pos, end, nodeKind, exact)
            if value > Swag.U8.Max
            {
                fail SerializationError{"TagBin v2 unsigned value does not fit u8"}
            }

            deref cast(*u8, destination) = cast(u8, value)

        case .U16, .PackedU16:
            let value = try .unsigned(pos, end, nodeKind, exact)
            if value > Swag.U16.Max
            {
                fail SerializationError{"TagBin v2 unsigned value does not fit u16"}
            }

            deref cast(*u16, destination) = cast(u16, value)

        case .U32, .PackedU32:
            let value = try .unsigned(pos, end, nodeKind, exact)
            if value > Swag.U32.Max
            {
                fail SerializationError{"TagBin v2 unsigned value does not fit u32"}
            }

            deref cast(*u32, destination) = cast(u32, value)

        case .U64, .PackedU64:
            deref cast(*u64, destination) = try .unsigned(pos, end, nodeKind, exact)

        case .F32, .PackedF32:
            if nodeKind != 5 or end - deref pos != 4
            {
                fail SerializationError{"TagBin v2 binary32 payload must contain four bytes"}
            }

            Memory.copy(destination, .input.buffer + deref pos, 4)
            deref pos += 4

        case .F64, .PackedF64:
            if nodeKind != 6 or end - deref pos != 8
            {
                fail SerializationError{"TagBin v2 binary64 payload must contain eight bytes"}
            }

            Memory.copy(destination, .input.buffer + deref pos, 8)
            deref pos += 8

        default:
            fail SerializationError{"TagBin v2 native type is unsupported"}
        }
    }

    // Size in bytes of one element of a packed or scalar kind.
    private func elementSize(kind: FastKind)->u64
    {
        switch kind
        {
        case .PackedS8, .PackedU8:    return 1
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
        case .PackedU8:  return .U8
        case .PackedU16: return .U16
        case .PackedU32: return .U32
        case .PackedU64: return .U64
        case .PackedF32: return .F32
        default:         return .F64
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
                fail SerializationError{"TagBin v2 static array count does not match its schema"}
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
                    fail SerializationError{"TagBin v2 rune is not a Unicode scalar value"}
                }
            }
        }
    }

    // Reads a numeric array: a packed kind-14 node, or the legacy kind-9 form.
    private mtd readNumericArray(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
    {
        let size    = .elementSize(field.kind)
        if nodeKind == 14
        {
            if deref pos >= end
            {
                fail SerializationError{"TagBin v2 value is truncated"}
            }

            let subtype = .input.buffer[deref pos]
            deref pos += 1
            let count = try .varint(pos, end)
            if not count or count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 packed array count is invalid"}
            }

            var expected = Serialization.TagBin2.PackedSigned
            switch field.kind
            {
            case .PackedU8, .PackedU16, .PackedU32, .PackedU64: expected = Serialization.TagBin2.PackedUnsigned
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

            let remaining = end - deref pos
            if expected == Serialization.TagBin2.PackedFloat32 or expected == Serialization.TagBin2.PackedFloat64
            {
                if count > remaining / size or count * size != remaining
                {
                    fail SerializationError{"TagBin v2 packed floating-point array length is invalid"}
                }
            }

            var values = try .openArray(field, destination, count, size)
            if expected == Serialization.TagBin2.PackedFloat32 or expected == Serialization.TagBin2.PackedFloat64
            {
                Memory.copy(values, .input.buffer + deref pos, remaining)
                deref pos += remaining
            }
            else if field.kind == .PackedS32
            {
                // Canonical ZigZag varints of at most five bytes, decoded in u32. One- and two-byte
                // values dominate: while five bytes remain they skip the per-byte bound checks.
                let buffer    = .input.buffer
                let fastLimit = end >= 5 ? end - 4 : 0
                var cursor    = deref pos
                var out       = cast([*]s32, values)
                var index     = 0_u64
                while index < count
                {
                    if cursor < fastLimit
                    {
                        let first = cast(u32, buffer[cursor])
                        if first < 0x80
                        {
                            out[index] = cast(s32, first >> 1) ^ -cast(s32, first & 1)
                            cursor     += 1
                            index      += 1
                            continue
                        }

                        let second = cast(u32, buffer[cursor + 1])
                        if second < 0x80 and second
                        {
                            let encoded = (first & 0x7F) | (second << 7)
                            out[index] = cast(s32, encoded >> 1) ^ -cast(s32, encoded & 1)
                            cursor     += 2
                            index      += 1
                            continue
                        }
                    }

                    if cursor >= end
                    {
                        fail SerializationError{"TagBin v2 varint is truncated"}
                    }

                    var byte = buffer[cursor]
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

                            byte = buffer[cursor]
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

                    out[index] = cast(s32, encoded >> 1) ^ -cast(s32, encoded & 1)
                    index      += 1
                }

                deref pos = cursor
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

            if deref pos != end
            {
                fail SerializationError{"TagBin v2 packed array payload contains trailing bytes"}
            }

            .closeArray(field, destination, count)
            .valueNodes += count
            try .checkElements(field, values, count)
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

        let first  = try .openArray(field, destination, count, size)
        let scalar = .scalarOf(field.kind)
        var out    = first
        for index in count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, ref itemKind)
            try .storeScalar(scalar, out, pos, itemEnd, itemKind, true)
            if deref pos != itemEnd
            {
                fail SerializationError{"TagBin v2 array element contains trailing bytes"}
            }

            out += size
            .closeArray(field, destination, index + 1)
        }

        try .checkElements(field, first, count)
    }

    // Reads an array of booleans or of strings: a packed kind-14 node, or the legacy kind-9 form.
    private mtd readBoolOrTextArray(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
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
            if deref pos >= end
            {
                fail SerializationError{"TagBin v2 value is truncated"}
            }

            let subtype = .input.buffer[deref pos]
            deref pos += 1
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
                if end - deref pos != byteCount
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

        let first = try .openArray(field, destination, count, element.sizeof)
        if nodeKind == 14 and not isText
        {
            let bits = .input.buffer + deref pos
            let out  = first
            for index in count
            {
                out[index] = (bits[index / 8] >> cast(u32, index % 8)) & 1
            }

            .closeArray(field, destination, count)
            deref pos       = end
            .valueNodes += count
            return
        }

        let initialize = Reflection.canDefaultInit(element)
        for index in count
        {
            if nodeKind == 14
            {
                let length = try .varint(pos, end)
                if length > Serialization.TagBin2.MaxStringBytes or length > end - deref pos
                {
                    fail SerializationError{"TagBin v2 packed text length is invalid"}
                }

                let slot = .arraySlot(field, destination, first, index, initialize)
                try .readText(cast(*String, slot), pos, deref pos + length, 7)
                continue
            }

            var itemKind: u8
            let itemEnd = try .header(pos, end, ref itemKind)
            let slot    = .arraySlot(field, destination, first, index, initialize)
            if isText
            {
                try .readText(cast(*String, slot), pos, itemEnd, itemKind)
            }
            else
            {
                if (itemKind != 1 and itemKind != 2) or deref pos != itemEnd
                {
                    fail SerializationError{"TagBin v2 boolean payload is invalid"}
                }

                deref cast(*bool, slot) = itemKind == 2
            }
        }

        if nodeKind == 14
        {
            .valueNodes += count
        }
    }

    private mtd readBytes(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind == 8
        {
            let count = end - deref pos
            if count > Serialization.TagBin2.MaxValueBytes
            {
                fail SerializationError{"TagBin v2 byte value exceeds the value limit"}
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
            fail SerializationError{"TagBin v2 sequence value has an unsupported kind"}
        }

        let count = try .varint(pos, end)
        if count > Serialization.TagBin2.MaxItems
        {
            fail SerializationError{"TagBin v2 array count exceeds the item limit"}
        }

        var out = try .openArray(field, destination, count, 1)
        for index in count
        {
            var itemKind: u8
            let itemEnd = try .header(pos, end, ref itemKind)
            try .storeScalar(.U8, out, pos, itemEnd, itemKind, true)
            if deref pos != itemEnd
            {
                fail SerializationError{"TagBin v2 array element contains trailing bytes"}
            }

            out += 1
            .closeArray(field, destination, index + 1)
        }
    }

    private mtd readText(destination: *String, pos: *u64, end: u64, nodeKind: u8) fail
    {
        if nodeKind == 0
        {
            if deref pos != end
            {
                fail SerializationError{"TagBin v2 null payload must be empty"}
            }

            Swag.drop(destination, 1)
            deref destination = #nodrop String{}
            return
        }

        if nodeKind != 7
        {
            fail SerializationError{"TagBin v2 text has the wrong kind"}
        }

        let count = end - deref pos
        if count > Serialization.TagBin2.MaxStringBytes
        {
            fail SerializationError{"TagBin v2 text exceeds the string limit"}
        }

        let bytes = Swag.makeSlice(.input.buffer + deref pos, count)
        if not fastIsValidText(bytes)
        {
            fail SerializationError{"TagBin v2 text is invalid UTF-8"}
        }

        try .charge(count)
        var decoded = String.from(cast(string, bytes))
        Swag.drop(destination, 1)
        deref destination = #nodrop #move decoded
        deref pos         = end
    }

    // Removes the string owners a borrowed field kept in the sidecar, up to index `limit`.
    private func dropOwners(sidecar: *Array!{Serialization.UnknownField}, id: u32, limit: u64)
    {
        var bound = limit
        var index = 0_u64
        while index < bound
        {
            let owner = sidecar.opIndexPtr(index)
            if owner.id == id and owner.ownsStringView
            {
                sidecar.removeAtOrdered(index)
                bound -= 1
                continue
            }

            index += 1
        }
    }

    // Reads a borrowed `string` or `maybe string` field. Its text is owned by a sidecar entry, and the
    // owners an earlier decode left for the same field are released once the view is replaced.
    private mtd readBorrowedText(field: *const FastField, destination: [*]u8, pos: *u64, end: u64, nodeKind: u8,
                                 sidecar: maybe *Array!{Serialization.UnknownField}) fail
    {
        if nodeKind == 0
        {
            if not field.nullable or deref pos != end
            {
                fail SerializationError{"TagBin v2 null is not valid for this borrowed string field"}
            }

            deref cast(*maybe string, destination) = null
            if sidecar
            {
                .dropOwners(sidecar, field.id, sidecar.count)
            }

            return
        }

        if nodeKind != 7
        {
            fail SerializationError{"TagBin v2 borrowed string has a non-text value"}
        }

        let count = end - deref pos
        if count > Serialization.TagBin2.MaxStringBytes
        {
            fail SerializationError{"TagBin v2 text exceeds the string limit"}
        }

        let bytes = Swag.makeSlice(.input.buffer + deref pos, count)
        if not fastIsValidText(bytes)
        {
            fail SerializationError{"TagBin v2 text is invalid UTF-8"}
        }

        if not sidecar
        {
            fail SerializationError{"TagBin v2 borrowed string needs a TagBinUnknownFields sidecar"}
        }

        try .charge(count)
        var owner = String.from(cast(string, bytes))

        // Force heap backing so the view stays valid when the sidecar array moves.
        owner.reserve(Math.max(owner.count + 1, 17))
        try .charge(#typeof(Serialization.UnknownField).sizeof)
        sidecar.add(Serialization.UnknownField{id: field.id, value: Serialization.Value.nullValue(),
                                               ownsStringView: true, stringOwner: #move owner})
        deref cast(*string, destination) = sidecar.backPtr().stringOwner.toString()
        .dropOwners(sidecar, field.id, sidecar.count - 1)
        deref pos = end
    }

    // Reads one field value whose bytes are exactly `[pos, fieldEnd)`.
    private mtd readField(field: *const FastField, destination: [*]u8, pos: *u64, fieldEnd: u64, depth: u64,
                          sidecar: maybe *Array!{Serialization.UnknownField}) fail
    {
        let nodeStart = deref pos
        var nodeKind: u8
        let end = try .header(pos, fieldEnd, ref nodeKind)
        switch field.kind
        {
        case .ValueNode:
            deref pos = nodeStart
            try .readValueNode(field, destination, pos, fieldEnd, depth)

        case .Bool:
            if (nodeKind != 1 and nodeKind != 2) or deref pos != end
            {
                fail SerializationError{"TagBin v2 boolean payload is invalid"}
            }

            deref cast(*bool, destination) = nodeKind == 2

        case .S8, .S16, .S32, .S64, .U8, .U16, .U32, .U64, .F32, .F64:
            try .storeScalar(field.kind, destination, pos, end, nodeKind, true)
            if field.enumType and not Reflection.hasDeclaredValue(field.enumType, destination)
            {
                fail SerializationError{"serialized value is not a member of the requested enum"}
            }

            if field.isRune and not Utf8.isValidRune(cast(rune, deref cast(*u32, destination)))
            {
                fail SerializationError{"TagBin v2 rune is not a Unicode scalar value"}
            }

        case .Text:
            try .readText(cast(*String, destination), pos, end, nodeKind)

        case .BorrowedText:
            try .readBorrowedText(field, destination, pos, end, nodeKind, sidecar)

        case .Bytes:
            try .readBytes(field, destination, pos, end, nodeKind)

        case .PackedS8, .PackedS16, .PackedS32, .PackedS64,
             .PackedU8, .PackedU16, .PackedU32, .PackedU64, .PackedF32, .PackedF64:
            try .readNumericArray(field, destination, pos, end, nodeKind)

        case .PackedBool, .PackedText:
            try .readBoolOrTextArray(field, destination, pos, end, nodeKind)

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
            let first   = try .openArray(field, destination, count, element.sizeof)
            let initialize = Reflection.canDefaultInit(element)
            let cleared    = field.zeroInit and not field.fixedCount
            let array      = cast(*Array!{u8}, destination)
            for index in count
            {
                var itemKind: u8
                let itemEnd = try .header(pos, end, ref itemKind)
                var slot: [*]u8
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
            fail SerializationError{"TagBin v2 field contains trailing value bytes"}
        }
    }

    // Reads a nested record node: type ID, version, then the record body.
    private mtd readRecordNode(record: *const FastRecord, destination: [*]u8, pos: *u64, end: u64,
                               nodeKind: u8, depth: u64) fail
    {
        if nodeKind != 11 or end - deref pos < 16
        {
            fail SerializationError{"TagBin v2 struct value is not a record"}
        }

        if not Slice.equals(Swag.makeSlice(.input.buffer + deref pos, 16), record.typeId.bytes)
        {
            fail SerializationError{"TagBin v2 record type ID does not match the requested schema"}
        }

        deref pos += 16
        let version = try .varint(pos, end)
        if version > Swag.U32.Max
        {
            fail SerializationError{"TagBin v2 record type ID does not match the requested schema"}
        }

        try .readBody(record, destination, pos, end, depth)
    }

    // Validates an unknown field and keeps it in the sidecar when the record has one. It lives out
    // of the field loop so that the loop does not carry the decoded value's storage.
    private mtd readUnknown(id: u32, start, length, depth: u64, sidecar: maybe *Array!{Serialization.UnknownField}) fail
    {
        // Unknown fields are skipped, but they must still be well-formed values.
        let raw   = Swag.makeSlice(.input.buffer + start, length)
        var value = try Serialization.TagBin2.decodeValueBytesWithSharedBudget(raw, ref .valueNodes,
                                                                               ref .allocationBytes, depth)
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
        let value = try Serialization.TagBin2.decodeValueBytesWithSharedBudget(raw, ref .valueNodes,
                                                                               ref .allocationBytes, depth + 1)
        deref pos = fieldEnd
        try Serialization.TagBin2.decodeTypedValue(destination, field.element, ref value, depth + 1)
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
        if count > Serialization.TagBin2.MaxItems or count > (end - deref pos) / 4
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
        let buffer = .input.buffer
        for count
        {
            // A field ID and a frame length below 128 are one byte each: read both without a call.
            var id, length: u64
            let at = deref pos
            if end - at >= 2 and buffer[at] < 0x80 and buffer[at + 1] < 0x80
            {
                id     = buffer[at]
                length = buffer[at + 1]
                deref pos  = at + 2
            }
            else
            {
                id     = try .varint(pos, end)
                length = try .varint(pos, end)
            }

            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > Serialization.TagBin2.MaxValueBytes or
               length > end - deref pos
            {
                fail SerializationError{"TagBin v2 record field framing is invalid"}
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
            fail SerializationError{"TagBin v2 record payload contains trailing bytes"}
        }
    }

    // Decodes a complete document into `destination`, a record of the type `root` describes.
    mtd decode(root: *const FastRecord, destination: [*]u8) fail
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
        Memory.copy(ref typeId.bytes, input.buffer + 16, 16)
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
        try .readBody(root, destination, ref pos, input.count, 0)
    }
}
