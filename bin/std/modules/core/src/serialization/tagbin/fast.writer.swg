#global #[Swag.Proven(.BoundCheck)]
#global namespace Serialization
#global namespace TagBin
#global public

using Swag, Core.Errors

// Writes a reflected record straight into one owned buffer, following a pre-resolved
// [[FastRecord]] plan. The bytes are identical to those of the general writer.
//
// Length prefixes use the shortest varint, as the format requires. The writer reserves the
// width the previous node of the same field needed and moves the payload only when the guess
// is wrong, so an array of similar records settles after its first element.
#[Swag.NoDoc]
struct FastWriter
{
    bytes:    Array!{u8}
    hints:    Array!{u8}
    nodes:    u64
    invalid:  bool
    collides: bool     // A retained unknown field reuses a known or duplicate field ID.
    fallback: bool     // A tuple failed its `Value` conversion; the caller reruns the general path.
}

// Writes `value` as a canonical varint at `dst` and returns its width.
private func fastPutVarint(dst: [*]u8, value: u64)->u64
{
    var current = value
    var width   = 0_u64
    while current >= 0x80
    {
        dst[width] = cast(u8, (current & 0x7F) | 0x80)
        width      += 1
        current    >>= 7
    }

    dst[width] = cast(u8, current)
    return width + 1
}

private func fastVarintWidth(value: u64)->u64
{
    var width     = 1_u64
    var remaining = value
    while remaining >= 0x80
    {
        width     += 1
        remaining >>= 7
    }

    return width
}

// Returns the first element of an array field and stores its element count in `count`.
private func fastArrayView(field: *const FastField, source: [*] const u8, count: *u64)->[*] const u8
{
    if field.fixedCount
    {
        deref count = field.fixedCount
        return source
    }

    let array = cast(*const Array!{u8}, source)
    deref count = array.count
    return cast(maybe [*] const u8, array.buffer) orelse source
}

private func fastZigzag(value: s64)->u64
{
    let raw = cast #wrap (u64, value)
    return (raw << 1) ^ (0_u64 - #wrap (raw >> 63))
}

impl FastWriter
{
    // Makes room for `extra` more bytes, failing the document when it would exceed the limit.
    private mtd room(extra: u64)
    {
        if .bytes.capacity - .bytes.count >= extra + 16
        {
            return
        }

        if extra > Serialization.TagBin.MaxDocumentBytes or
           .bytes.count > Serialization.TagBin.MaxDocumentBytes - extra
        {
            .invalid = true
            return
        }

        .bytes.grow(.bytes.count + extra + 16)
    }

    private mtd cursor()->[*]u8 => .bytes.storage() + .bytes.count

    // Reserves the length bytes of a node and returns their offset.
    private mtd openLength(slot: u64)->u64
    {
        let offset = .bytes.count
        .bytes.count += cast(u64, .hints[slot])
        return offset
    }

    // Writes the length of the node whose payload follows `offset`, moving the payload when
    // the reserved width was wrong.
    private mtd closeLength(offset, slot: u64)
    {
        let reserved     = cast(u64, .hints[slot])
        let payloadStart = offset + reserved
        let length       = .bytes.count - payloadStart
        if length > Serialization.TagBin.MaxValueBytes
        {
            .invalid = true
            return
        }

        let width = fastVarintWidth(length)
        if width != reserved
        {
            if width > reserved
            {
                .room(width - reserved)
                if .invalid
                {
                    return
                }
            }

            let storage = .bytes.storage()
            Memory.copyOverlapping(storage + offset + width, storage + payloadStart, length)
            .bytes.count = .bytes.count + width - reserved
            .hints[slot] = cast(u8, width)
        }

        discard fastPutVarint(.bytes.storage() + offset, length)
    }

    private mtd writeId(field: *const FastField)
    {
        deref cast(*u64, .cursor()) = field.idBytes
        .bytes.count += field.idWidth
    }

    // Writes the signed ZigZag node of a scalar: kind 3, payload length, varint.
    private mtd writeSignedField(field: *const FastField, value: s64)
    {
        .room(32)
        .writeId(field)
        let code  = fastZigzag(value)
        let width = fastVarintWidth(code)
        var dst   = .cursor()
        dst[0]       = cast(u8, 2 + width)
        dst[1]       = 3
        dst[2]       = cast(u8, width)
        .bytes.count += 3 + fastPutVarint(dst + 3, code)
    }

    private mtd writeUnsignedField(field: *const FastField, value: u64)
    {
        .room(32)
        .writeId(field)
        let width = fastVarintWidth(value)
        var dst   = .cursor()
        dst[0]       = cast(u8, 2 + width)
        dst[1]       = 4
        dst[2]       = cast(u8, width)
        .bytes.count += 3 + fastPutVarint(dst + 3, value)
    }

    private mtd writePackedField(field: *const FastField, buffer: [*] const u8, count: u64)
    {
        if count > Serialization.TagBin.MaxItems
        {
            .invalid = true
            return
        }

        .room(64)
        .writeId(field)
        if not count
        {
            // An empty array is a plain kind-9 node with a zero count.
            var empty = .cursor()
            empty[0]     = 3
            empty[1]     = 9
            empty[2]     = 1
            empty[3]     = 0
            .bytes.count += 4
            .nodes       += 1
            return
        }

        if count > Serialization.TagBin.MaxNodes - .nodes
        {
            .invalid = true
            return
        }

        .nodes += count + 1
        let wireOffset = .openLength(field.hintIndex)
        let wireStart  = .bytes.count
        let nodeOffset = wireStart + 1
        .room(count * 10 + 32)
        if .invalid
        {
            return
        }

        var dst = .cursor()
        dst[0]       = 14
        .bytes.count += 1
        let lengthOffset = .openLength(field.hintIndex + 1)
        dst = .cursor()
        var subtype = 1_u8
        switch field.kind
        {
        case .PackedU8, .PackedU16, .PackedU32, .PackedU64: subtype = 2
        case .PackedF32: subtype = 3
        case .PackedF64: subtype = 4
        default:         break
        }

        dst[0]       = subtype
        .bytes.count += 1 + fastPutVarint(dst + 1, count)

        let source = buffer
        dst = .cursor()
        var used = 0_u64
        switch field.kind
        {
        case .PackedS8:
            let values = cast([*] const s8, source)
            for index in count
            {
                used += fastPutVarint(dst + used, fastZigzag(values[index]))
            }

        case .PackedS16:
            let values = cast([*] const s16, source)
            for index in count
            {
                used += fastPutVarint(dst + used, fastZigzag(values[index]))
            }

        case .PackedS32:
            let values = cast([*] const s32, source)
            for index in count
            {
                // ZigZag in u32 is enough for every s32 and keeps the loop narrow.
                let raw     = cast #wrap (u32, values[index])
                var encoded = (raw << 1) ^ (0_u32 - #wrap (raw >> 31))
                if encoded < 0x80
                {
                    dst[used] = cast(u8, encoded)
                    used      += 1
                    continue
                }

                // Two bytes cover the common mid-range, five the whole of s32.
                dst[used] = cast(u8, (encoded & 0x7F) | 0x80)
                encoded   >>= 7
                used      += 1
                if encoded < 0x80
                {
                    dst[used] = cast(u8, encoded)
                    used      += 1
                    continue
                }

                while encoded >= 0x80
                {
                    dst[used] = cast(u8, (encoded & 0x7F) | 0x80)
                    used      += 1
                    encoded   >>= 7
                }

                dst[used] = cast(u8, encoded)
                used      += 1
            }

        case .PackedS64:
            let values = cast([*] const s64, source)
            for index in count
            {
                used += fastPutVarint(dst + used, fastZigzag(values[index]))
            }

        case .PackedU8:
            for index in count
            {
                used += fastPutVarint(dst + used, source[index])
            }

        case .PackedU16:
            let values = cast([*] const u16, source)
            for index in count
            {
                used += fastPutVarint(dst + used, values[index])
            }

        case .PackedU32:
            let values = cast([*] const u32, source)
            if field.isRune
            {
                for index in count
                {
                    if not Utf8.isValidRune(cast(rune, values[index]))
                    {
                        .invalid = true
                        return
                    }
                }
            }

            for index in count
            {
                used += fastPutVarint(dst + used, values[index])
            }

        case .PackedU64:
            let values = cast([*] const u64, source)
            for index in count
            {
                used += fastPutVarint(dst + used, values[index])
            }

        case .PackedF32:
            used = count * 4
            Memory.copy(dst, source, used)

        case .PackedF64:
            used = count * 8
            Memory.copy(dst, source, used)

        default:
            .invalid = true
            return
        }

        .bytes.count += used
        .closeLength(lengthOffset, field.hintIndex + 1)
        .closeLength(wireOffset, field.hintIndex)
        discard nodeOffset
    }

    // Writes a packed array of booleans (LSB-first bits) or of strings (length + bytes).
    private mtd writeBoolOrTextArray(field: *const FastField, buffer: [*] const u8, count: u64)
    {
        if count > Serialization.TagBin.MaxItems
        {
            .invalid = true
            return
        }

        .room(64)
        .writeId(field)
        if not count
        {
            var empty = .cursor()
            empty[0]     = 3
            empty[1]     = 9
            empty[2]     = 1
            empty[3]     = 0
            .bytes.count += 4
            .nodes       += 1
            return
        }

        if count > Serialization.TagBin.MaxNodes - .nodes
        {
            .invalid = true
            return
        }

        .nodes += count + 1
        var payloadBytes = (count + 7) / 8
        let strideSize   = (unwrap field.element).sizeof
        let source       = buffer
        if field.kind == .PackedText
        {
            payloadBytes = 0
            for index in count
            {
                let text = cast(*const Core.String, source + index * strideSize).toString()
                let item = cast([..] const u8, text)
                if item.count > Serialization.TagBin.MaxStringBytes or not fastIsValidText(item)
                {
                    .invalid = true
                    return
                }

                payloadBytes += fastVarintWidth(item.count) + item.count
            }
        }

        let wireOffset = .openLength(field.hintIndex)
        .room(payloadBytes + 48)
        if .invalid
        {
            return
        }

        var dst = .cursor()
        dst[0]       = 14
        .bytes.count += 1
        let lengthOffset = .openLength(field.hintIndex + 1)
        dst    = .cursor()
        dst[0] = field.kind == .PackedText ? 5 : 0
        var used = 1 + fastPutVarint(dst + 1, count)
        if field.kind == .PackedText
        {
            for index in count
            {
                let text = cast(*const Core.String, source + index * strideSize).toString()
                let item = cast([..] const u8, text)
                used += fastPutVarint(dst + used, item.count)
                if item.count
                {
                    Memory.copy(dst + used, item.buffer, item.count)
                }

                used += item.count
            }
        }
        else
        {
            let bits = dst + used
            for index in payloadBytes
            {
                bits[index] = 0
            }

            for index in count
            {
                if source[index]
                {
                    bits[index / 8] |= cast(u8, 1_u32 << cast(u32, index % 8))
                }
            }

            used += payloadBytes
        }

        .bytes.count += used
        .closeLength(lengthOffset, field.hintIndex + 1)
        .closeLength(wireOffset, field.hintIndex)
    }

    private mtd writeText(field: *const FastField, text: string)
    {
        let bytes = cast([..] const u8, text)
        if bytes.count > Serialization.TagBin.MaxStringBytes or not fastIsValidText(bytes)
        {
            .invalid = true
            return
        }

        .room(bytes.count + 32)
        if .invalid
        {
            return
        }

        .writeId(field)
        let countWidth = fastVarintWidth(bytes.count)
        var dst        = .cursor()
        var used       = fastPutVarint(dst, 1 + countWidth + bytes.count)
        dst[used] = 7
        used      += 1
        used      += fastPutVarint(dst + used, bytes.count)
        if bytes.count
        {
            Memory.copy(dst + used, bytes.buffer, bytes.count)
        }

        .bytes.count += used + bytes.count
        .nodes       += 1
    }

    private mtd writeBytes(field: *const FastField, buffer: [*] const u8, count: u64)
    {
        if count > Serialization.TagBin.MaxValueBytes
        {
            .invalid = true
            return
        }

        .room(count + 32)
        if .invalid
        {
            return
        }

        .writeId(field)
        var dst  = .cursor()
        var used = fastPutVarint(dst, 1 + fastVarintWidth(count) + count)
        dst[used] = 8
        used      += 1
        used      += fastPutVarint(dst + used, count)
        if count
        {
            Memory.copy(dst + used, buffer, count)
        }

        .bytes.count += used + count
        .nodes       += 1
    }

    // Writes the retained unknown fields whose ID is below `id`, in ascending order.
    private mtd emitUnknownBefore(list: *const Array!{Serialization.UnknownField}, order: *Array!{u64}, next: *u64, id, depth: u64)
    {
        while deref next < order.count
        {
            let entry = list.storage() + order[deref next]
            if entry.id == id
            {
                .invalid  = true
                .collides = true
                return
            }

            if entry.id > id
            {
                return
            }

            deref next += 1
            let raw = Serialization.TagBin.encodeValueBytesWithBudget(ref entry.value, ref .nodes, depth)
            if raw.isEmpty()
            {
                .invalid = true
                return
            }

            .room(raw.count + 32)
            if .invalid
            {
                return
            }

            var dst  = .cursor()
            var used = fastPutVarint(dst, entry.id)
            used += fastPutVarint(dst + used, raw.count)
            Memory.copy(dst + used, unwrap raw.buffer, raw.count)
            .bytes.count += used + raw.count
        }
    }

    // Writes a tuple field through the generic `Value` writer, which decides its exact node shape.
    private mtd writeValueNode(field: *const FastField, source: [*] const u8, depth: u64)
    {
        var value: Value
        catch Serialization.TagBin.encodeTypedValueInto(ref value, source, field.element, depth + 1)
        {
            .invalid  = true
            .fallback = true
            return
        }

        let raw = Serialization.TagBin.encodeValueBytesWithBudget(ref value, ref .nodes, depth)
        if raw.isEmpty()
        {
            .invalid = true
            return
        }

        .room(raw.count + 32)
        if .invalid
        {
            return
        }

        .writeId(field)
        var dst  = .cursor()
        var used = fastPutVarint(dst, raw.count)
        Memory.copy(dst + used, unwrap raw.buffer, raw.count)
        .bytes.count += used + raw.count
    }

    // Writes the count and the fields of one record body, merging in the retained unknown fields.
    private mtd writeFields(record: *const FastRecord, data: [*] const u8, depth: u64)
    {
        var order:   Array!{u64}
        var next = 0_u64
        var sidecar: maybe *const Array!{Serialization.UnknownField}
        if record.hasSidecar
        {
            let list = cast(*const Array!{Serialization.UnknownField}, data + record.sidecarOffset)
            sidecar = list
            for entry, index in list.toSlice()
            {
                if entry.ownsStringView
                {
                    continue
                }

                if not entry.id
                {
                    .invalid = true
                    return
                }

                order.add(index)
            }

            order.sort(func|list|(left, right: u64)->s32 => list[left].id <=> list[right].id)
            for index in 1 until order.count
            {
                if list[order[index - 1]].id == list[order[index]].id
                {
                    .invalid  = true
                    .collides = true
                    return
                }
            }
        }

        if record.fields.count + order.count > Serialization.TagBin.MaxItems
        {
            .invalid = true
            return
        }

        .room(32)
        .bytes.count += fastPutVarint(.cursor(), record.fields.count + order.count)
        for ref field in record.fields
        {
            if .invalid
            {
                return
            }

            if sidecar
            {
                .emitUnknownBefore(sidecar, ref order, ref next, field.id, depth)
            }

            let source = data + field.offset
            switch field.kind
            {
            case .ValueNode:
                .writeValueNode(field, source, depth)

            case .Bool:
                .room(16)
                .writeId(field)
                var dst = .cursor()
                dst[0]       = 2
                dst[1]       = deref cast(*const bool, source) ? 2 : 1
                dst[2]       = 0
                .bytes.count += 3
                .nodes       += 1

            case .S8:
                .writeSignedField(field, deref cast(*const s8, source))

            case .S16:
                .writeSignedField(field, deref cast(*const s16, source))

            case .S32:
                .writeSignedField(field, deref cast(*const s32, source))

            case .S64:
                .writeSignedField(field, deref cast(*const s64, source))

            case .U8:
                .writeUnsignedField(field, deref cast(*const u8, source))

            case .U16:
                .writeUnsignedField(field, deref cast(*const u16, source))

            case .U32:
                let value = deref cast(*const u32, source)
                if field.isRune and not Utf8.isValidRune(cast(rune, value))
                {
                    .invalid = true
                    return
                }

                .writeUnsignedField(field, value)

            case .U64:
                .writeUnsignedField(field, deref cast(*const u64, source))

            case .F32:
                .room(16)
                .writeId(field)
                var dst = .cursor()
                dst[0] = 6
                dst[1] = 5
                dst[2] = 4
                Memory.copy(dst + 3, source, 4)
                .bytes.count += 7
                .nodes       += 1

            case .F64:
                .room(24)
                .writeId(field)
                var dst = .cursor()
                dst[0] = 10
                dst[1] = 6
                dst[2] = 8
                Memory.copy(dst + 3, source, 8)
                .bytes.count += 11
                .nodes       += 1

            case .Text:
                .writeText(field, cast(*const Core.String, source).toString())

            case .BorrowedText:
                if not field.nullable
                {
                    .writeText(field, deref cast(*const string, source))
                }
                else
                {
                    let text = deref cast(*const maybe string, source)
                    if text
                    {
                        .writeText(field, text)
                    }
                    else
                    {
                        // A null string is a kind-0 node with an empty payload.
                        .room(16)
                        .writeId(field)
                        var dst = .cursor()
                        dst[0]       = 2
                        dst[1]       = 0
                        dst[2]       = 0
                        .bytes.count += 3
                        .nodes       += 1
                    }
                }

            case .Bytes:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writeBytes(field, buffer, count)

            case .PackedS8, .PackedS16, .PackedS32, .PackedS64, .PackedU8,
                 .PackedU16, .PackedU32, .PackedU64, .PackedF32, .PackedF64:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writePackedField(field, buffer, count)

            case .PackedBool, .PackedText:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writeBoolOrTextArray(field, buffer, count)

            case .Record:
                .room(32)
                .writeId(field)
                let wireOffset = .openLength(field.hintIndex)
                .writeRecordNode(unwrap field.record, source, field.hintIndex + 1, depth)
                .closeLength(wireOffset, field.hintIndex)

            case .RecordArray:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                if count > Serialization.TagBin.MaxItems
                {
                    .invalid = true
                    return
                }

                .room(32)
                .writeId(field)
                let wireOffset = .openLength(field.hintIndex)
                .room(16)
                var dst = .cursor()
                dst[0]       = 9
                .bytes.count += 1
                let lengthOffset = .openLength(field.hintIndex + 1)
                .room(16)
                .bytes.count += fastPutVarint(.cursor(), count)
                .nodes       += 1
                let nested = unwrap field.record
                let size   = (unwrap nested.structType).sizeof
                var item   = buffer
                for count
                {
                    .writeRecordNode(field.record, item, field.hintIndex + 2, depth)
                    if .invalid
                    {
                        return
                    }

                    item += size
                }

                .closeLength(lengthOffset, field.hintIndex + 1)
                .closeLength(wireOffset, field.hintIndex)
            }
        }

        if sidecar and not .invalid
        {
            .emitUnknownBefore(sidecar, ref order, ref next, Swag.U64.Max, depth)
        }
    }

    // Writes a nested record node: kind 11, length, type ID, version, field count, fields.
    private mtd writeRecordNode(record: *const FastRecord, data: [*] const u8, slot: u64, depth: u64)
    {
        .nodes += 1
        if .nodes > Serialization.TagBin.MaxNodes
        {
            .invalid = true
            return
        }

        .room(record.header.count + 16)
        if .invalid
        {
            return
        }

        var dst = .cursor()
        dst[0]       = 11
        .bytes.count += 1
        let lengthOffset = .openLength(slot)
        .room(record.header.count + 16)
        Memory.copy(.cursor(), unwrap record.header.buffer, record.header.count)
        .bytes.count += record.header.count
        .writeFields(record, data, depth + 1)
        .closeLength(lengthOffset, slot)
    }

    // Encodes `data` as a complete document of the record described by `root`.
    mtd encode(root: *const FastRecord, data: [*] const u8)->Array!{u8} fail
    {
        .hints.resize(root.hintCount + 1)
        for index in .hints.count
        {
            .hints[index] = 1
        }

        .bytes.add("SWAGTB2\0")
        var header = ByteStream.openWrite(ref .bytes)
        header.setPosition(.bytes.count)
        header.writeLittleEndian(2_u16)
        header.writeLittleEndian(0_u16)
        header.writeLittleEndian(0_u32)
        .bytes.add(root.typeId.bytes)
        header = ByteStream.openWrite(ref .bytes)
        header.setPosition(.bytes.count)
        header.writeLittleEndian(root.version)
        header.writeLittleEndian(0_u64)
        header.writeLittleEndian(0_u32)

        .writeFields(root, data, 0)
        if .fallback
        {
            return {}
        }

        if .collides
        {
            fail SerializationError{"TagBin unknown field ID collides with a known field"}
        }

        if .invalid or .bytes.count > Serialization.TagBin.MaxDocumentBytes
        {
            fail SerializationError{"TagBin document contains an unsupported or invalid value"}
        }

        header = ByteStream.openWrite(ref .bytes)
        header.setPosition(36)
        header.writeLittleEndian(.bytes.count - Serialization.TagBin.HeaderSize)
        header.writeLittleEndian(Hash.crc32c(.bytes.toSlice()[Serialization.TagBin.HeaderSize to]))
        return #move .bytes
    }
}
