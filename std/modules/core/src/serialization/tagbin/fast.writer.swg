#global namespace Serialization
#global namespace TagBin
#global public

using Swag, Core.Errors

// Bytes kept free past every reservation, enough for the fixed-size start of one node.
private const FastSpareBytes = 64_u64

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

// Writes `value` as a varint, an unsigned LEB128 integer, and returns the number of bytes written.
#[Swag.Inline]
internal func putVarint(destination: [*] u8, value: u64)->u64
{
    var current = value
    var width: u64
    while current >= 0x80
    {
        destination[width] = cast(u8, (current & 0x7F) | 0x80)
        width   += 1
        current >>= 7
    }

    destination[width] = cast(u8, current)
    return width + 1
}

// Writes `count` integers as ZigZag varints at `destination`, which holds at least five bytes for
// each, and returns the number of bytes written.
//
// Most integer arrays hold this type, so it has its own loops, narrower than those of [[zigzag]].
func putPackedS32(destination: [*] u8, values: [*] const s32, count: u64)->u64
{
    var used: u64
    for index in count
    {
        let raw  = cast #wrap (u32, values[index])
        let code = (raw << 1) ^ (0_u32 - #wrap (raw >> 31))
        if code < 0x80
        {
            destination[used] = cast(u8, code)
            used += 1
        }
        else if code < 0x4000
        {
            destination[used]     = cast(u8, (code & 0x7F) | 0x80)
            destination[used + 1] = cast(u8, code >> 7)
            used += 2
        }
        else
        {
            used += putVarint(destination + used, code)
        }
    }

    return used
}

// Writes `count` integers at `dst` as ZigZag varints and returns the number of bytes written.
private func fastPutSigned!{T}(dst: [*]u8, source: [*] const u8, count: u64)->u64
{
    let values = cast([*] const T, source)
    var used   = 0_u64
    for index in count
    {
        used += putVarint(dst + used, zigzag(values[index]))
    }

    return used
}

// Writes `count` integers at `dst` as varints and returns the number of bytes written.
private func fastPutUnsigned!{T}(dst: [*]u8, source: [*] const u8, count: u64)->u64
{
    let values = cast([*] const T, source)
    var used   = 0_u64
    for index in count
    {
        used += putVarint(dst + used, values[index])
    }

    return used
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

impl FastWriter
{
    // Makes room for `extra` more bytes, failing the document when it would exceed the limit.
    //
    // A failure leaves the spare bytes available, so only a payload of variable size has to check
    // for it before writing.
    private mtd room(extra: u64)
    {
        if .bytes.capacity - .bytes.count >= extra + FastSpareBytes
        {
            return
        }

        if extra > MaxDocumentBytes or
           .bytes.count > MaxDocumentBytes - extra
        {
            .invalid = true
            return
        }

        .bytes.grow(.bytes.count + extra + FastSpareBytes)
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
        if length > MaxValueBytes
        {
            .invalid = true
            return
        }

        let width = varintWidth(length)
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

        discard putVarint(.bytes.storage() + offset, length)
    }

    private mtd writeId(field: *const FastField)
    {
        deref cast(*u64, .cursor()) = field.idBytes
        .bytes.count += field.idWidth
    }

    // Writes a complete node whose payload is the varint `code`.
    #[Swag.Inline]
    private mtd writeVarintField(field: *const FastField, kind: u8, code: u64)
    {
        let dst   = .openSmallNode(field, kind)
        let width = putVarint(dst + 3, code)
        .closeSmallNode(dst, width)
    }

    // Writes a complete node whose payload is `payload`, a few bytes at most.
    #[Swag.Inline]
    private mtd writeSmallField(field: *const FastField, kind: u8, payload: [..] const u8 = [])
    {
        let dst = .openSmallNode(field, kind)
        for byte, index in payload
        {
            dst[3 + index] = byte
        }

        .closeSmallNode(dst, payload.count)
    }

    // Starts a node of a few bytes and returns its address. The frame length, the kind and the
    // payload length take one byte each, and the payload follows them.
    #[Swag.Inline]
    private mtd openSmallNode(field: *const FastField, kind: u8)->[*] u8
    {
        .room(32)
        .writeId(field)
        let dst = .cursor()
        dst[1] = kind
        return dst
    }

    #[Swag.Inline]
    private mtd closeSmallNode(dst: [*] u8, payloadBytes: u64)
    {
        dst[0]       = cast(u8, 2 + payloadBytes)
        dst[2]       = cast(u8, payloadBytes)
        .bytes.count += 3 + payloadBytes
        .nodes       += 1
    }

    // Starts an array field of `count` elements. Returns false when nothing is left to write,
    // because the array is empty, written as a plain sequence, or exceeds a limit.
    private mtd openArray(field: *const FastField, count: u64)->bool
    {
        if count > MaxItems
        {
            .invalid = true
            return false
        }

        if not count
        {
            let zero = [0_u8]
            .writeSmallField(field, 9, zero)
            return false
        }

        if .nodes + count > MaxNodes
        {
            .invalid = true
            return false
        }

        .room(32)
        .writeId(field)
        .nodes += count + 1
        return true
    }

    // Starts a packed array payload of up to `payloadBytes` bytes. Returns the offsets of the two
    // lengths to close once the elements are written.
    private mtd openPacked(field: *const FastField, subtype: u8, count, payloadBytes: u64)->struct { wire, length: u64 }
    {
        let wireOffset = .openLength(field.hintIndex)
        .room(payloadBytes + 48)
        if .invalid
        {
            return {wireOffset, wireOffset}
        }

        .cursor()[0] = 14
        .bytes.count += 1
        let lengthOffset = .openLength(field.hintIndex + 1)
        .cursor()[0] = subtype
        .bytes.count += 1 + putVarint(.cursor() + 1, count)
        return {wireOffset, lengthOffset}
    }

    private mtd closePacked(field: *const FastField, wireOffset, lengthOffset: u64)
    {
        .closeLength(lengthOffset, field.hintIndex + 1)
        .closeLength(wireOffset, field.hintIndex)
    }

    // Writes a packed array of numbers.
    private mtd writeNumericArray(field: *const FastField, source: [*] const u8, count: u64)
    {
        if not .openArray(field, count)
        {
            return
        }

        let packed = .openPacked(field, packedSubtype(unwrap field.element), count, count * 10)
        if .invalid
        {
            return
        }

        if field.isRune
        {
            let runes = Swag.makeSlice(cast([*] const rune, source), count)
            for value in runes where not Utf8.isValidRune(value)
            {
                .invalid = true
                return
            }
        }

        let dst  = .cursor()
        var used = 0_u64
        switch field.kind
        {
        case .PackedS8:
            used = fastPutSigned!{s8}(dst, source, count)

        case .PackedS16:
            used = fastPutSigned!{s16}(dst, source, count)

        case .PackedS32:
            used = putPackedS32(dst, cast([*] const s32, source), count)

        case .PackedS64:
            used = fastPutSigned!{s64}(dst, source, count)

        case .PackedU8:
            used = fastPutUnsigned!{u8}(dst, source, count)

        case .PackedU16:
            used = fastPutUnsigned!{u16}(dst, source, count)

        case .PackedU32:
            used = fastPutUnsigned!{u32}(dst, source, count)

        case .PackedU64:
            used = fastPutUnsigned!{u64}(dst, source, count)

        case .PackedF32, .PackedF64:
            used = count * (field.kind == .PackedF32 ? 4 : 8)
            Memory.copy(dst, source, used)

        default:
            .invalid = true
            return
        }

        .bytes.count += used
        .closePacked(field, packed.wire, packed.length)
    }

    // Writes a packed array of booleans, one bit each from the least significant one.
    private mtd writeBoolArray(field: *const FastField, source: [*] const u8, count: u64)
    {
        if not .openArray(field, count)
        {
            return
        }

        let byteCount = (count + 7) / 8
        let packed    = .openPacked(field, PackedBool, count, byteCount)
        if .invalid
        {
            return
        }

        let bits = .cursor()
        Memory.clear(bits, byteCount)
        for index in count where source[index] != 0
        {
            bits[index / 8] |= cast(u8, 1_u32 << cast(u32, index % 8))
        }

        .bytes.count += byteCount
        .closePacked(field, packed.wire, packed.length)
    }

    // Writes a packed array of strings, each one a length and its bytes.
    private mtd writeTextArray(field: *const FastField, source: [*] const u8, count: u64)
    {
        if not .openArray(field, count)
        {
            return
        }

        let texts = Swag.makeSlice(cast([*] const Core.String, source), count)
        var payloadBytes: u64
        for ref text in texts
        {
            let bytes = cast([..] const u8, text.toString())
            if bytes.count > MaxStringBytes or not fastIsValidText(bytes)
            {
                .invalid = true
                return
            }

            payloadBytes += varintWidth(bytes.count) + bytes.count
        }

        let packed = .openPacked(field, PackedText, count, payloadBytes)
        if .invalid
        {
            return
        }

        for ref text in texts
        {
            .appendCounted(cast([..] const u8, text.toString()))
        }

        .closePacked(field, packed.wire, packed.length)
    }

    // Appends the length of `bytes` and the bytes themselves. The caller has made room for them.
    #[Swag.Inline]
    private mtd appendCounted(bytes: [..] const u8)
    {
        let dst  = .cursor()
        let used = putVarint(dst, bytes.count)
        if bytes.count
        {
            Memory.copy(dst + used, bytes.buffer, bytes.count)
        }

        .bytes.count += used + bytes.count
    }

    private mtd writeText(field: *const FastField, text: string)
    {
        let bytes = cast([..] const u8, text)
        if bytes.count > MaxStringBytes or not fastIsValidText(bytes)
        {
            .invalid = true
            return
        }

        .writeBlob(field, 7, bytes)
    }

    private mtd writeBytes(field: *const FastField, buffer: [*] const u8, count: u64)
    {
        if count > MaxValueBytes
        {
            .invalid = true
            return
        }

        .writeBlob(field, 8, Swag.makeSlice(buffer, count))
    }

    // Writes a complete node whose payload is `bytes`.
    private mtd writeBlob(field: *const FastField, kind: u8, bytes: [..] const u8)
    {
        .room(bytes.count + 32)
        if .invalid
        {
            return
        }

        .writeId(field)
        let dst  = .cursor()
        let used = putVarint(dst, 1 + varintWidth(bytes.count) + bytes.count)
        dst[used]    = kind
        .bytes.count += used + 1
        .nodes       += 1
        .appendCounted(bytes)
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
            let raw = encodeValueBytesWithBudget(ref entry.value, ref .nodes, depth)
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

            .bytes.count += putVarint(.cursor(), entry.id)
            .appendCounted(raw.toSlice())
        }
    }

    // Writes a tuple field through the generic `Value` writer, which decides its exact node shape.
    private mtd writeValueNode(field: *const FastField, source: [*] const u8, depth: u64)
    {
        var value: Value
        catch encodeTypedValueInto(ref value, source, field.element, depth + 1)
        {
            .invalid  = true
            .fallback = true
            return
        }

        let raw = encodeValueBytesWithBudget(ref value, ref .nodes, depth)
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
        .appendCounted(raw.toSlice())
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

        if record.fields.count + order.count > MaxItems
        {
            .invalid = true
            return
        }

        .room(32)
        .bytes.count += putVarint(.cursor(), record.fields.count + order.count)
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
                .writeSmallField(field, deref cast(*const bool, source) ? 2 : 1)

            case .S8:
                .writeVarintField(field, 3, zigzag(deref cast(*const s8, source)))

            case .S16:
                .writeVarintField(field, 3, zigzag(deref cast(*const s16, source)))

            case .S32:
                .writeVarintField(field, 3, zigzag(deref cast(*const s32, source)))

            case .S64:
                .writeVarintField(field, 3, zigzag(deref cast(*const s64, source)))

            case .U8:
                .writeVarintField(field, 4, deref cast(*const u8, source))

            case .U16:
                .writeVarintField(field, 4, deref cast(*const u16, source))

            case .U32:
                let value = deref cast(*const u32, source)
                if field.isRune and not Utf8.isValidRune(cast(rune, value))
                {
                    .invalid = true
                    return
                }

                .writeVarintField(field, 4, value)

            case .U64:
                .writeVarintField(field, 4, deref cast(*const u64, source))

            case .F32:
                .writeSmallField(field, 5, Swag.makeSlice(source, 4))

            case .F64:
                .writeSmallField(field, 6, Swag.makeSlice(source, 8))

            case .Text:
                .writeText(field, cast(*const Core.String, source).toString())

            case .BorrowedText:
                let text = deref cast(*const maybe string, source)
                if text or not field.nullable
                {
                    .writeText(field, text orelse "")
                }
                else
                {
                    // A null string is a node with an empty payload.
                    .writeSmallField(field, 0)
                }

            case .Bytes:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writeBytes(field, buffer, count)

            case .PackedS8, .PackedS16, .PackedS32, .PackedS64, .PackedU8,
                 .PackedU16, .PackedU32, .PackedU64, .PackedF32, .PackedF64:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writeNumericArray(field, buffer, count)

            case .PackedBool:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writeBoolArray(field, buffer, count)

            case .PackedText:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                .writeTextArray(field, buffer, count)

            case .Record:
                .room(32)
                .writeId(field)
                let wireOffset = .openLength(field.hintIndex)
                .writeRecordNode(unwrap field.record, source, field.hintIndex + 1, depth)
                .closeLength(wireOffset, field.hintIndex)

            case .RecordArray:
                var count: u64
                let buffer = fastArrayView(field, source, ref count)
                if count > MaxItems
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
                .bytes.count += putVarint(.cursor(), count)
                .nodes       += 1
                let nested = unwrap field.record
                let size   = (unwrap nested.structType).sizeof
                var item   = buffer
                for _ in count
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
        if .nodes > MaxNodes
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
        where ends .bytes
        where ends .hints
    {
        .hints.resize(root.hintCount + 1)
        for index in .hints.count
        {
            .hints[index] = 1
        }

        beginDocument(ref .bytes, root.typeId, root.version)
        .writeFields(root, data, 0)
        if .fallback
        {
            return {}
        }

        if .collides
        {
            fail SerializationError{"TagBin unknown field ID collides with a known field"}
        }

        if .invalid or
           .nodes > MaxNodes or
           .bytes.count > MaxDocumentBytes
        {
            fail SerializationError{"TagBin document contains an unsupported or invalid value"}
        }

        finishDocument(ref .bytes)
        return #move .bytes
    }
}
