#global public
#global namespace Serialization

using Core.Errors

// Encodes and decodes the experimental TagBin v2 generic value envelope.
// The v2 wire format is a draft and is independent of the existing v1 format. All-zero type IDs are reserved.
namespace TagBin2
{
    const HeaderSize           = 48_u64
    const MaxDocumentBytes     = 256_u64 * 1024 * 1024
    const MaxValueBytes        = 64_u64 * 1024 * 1024
    const MaxStringBytes       = 16_u64 * 1024 * 1024
    const MaxItems             = 1_000_000_u64
    const MaxNodes             = 4_000_000_u64
    const MaxDepth             = 128_u64
    const TemporaryPrefixBytes = (MaxDepth * 2 + 1) * 10

    private struct DecodeState
    {
        nodes: u64
    }

    private struct EncodeState
    {
        nodes: u64
    }

    private struct EncodedEntry
    {
        id:    u32
        index: u64
    }

    private struct EncodedMapEntry
    {
        key:   Array!{u8}
        index: u64
    }

    private func compareBytes(left: const [..] u8, right: const [..] u8)->s32
    {
        let common = Math.min(left.count, right.count)
        for index in common
        {
            if left[index] < right[index]
            {
                return -1
            }

            if left[index] > right[index]
            {
                return 1
            }
        }

        if left.count < right.count
        {
            return -1
        }

        if left.count > right.count
        {
            return 1
        }

        return 0
    }

    private func appendVarint(destination: *Array!{u8}, value: u64)
    {
        var current = value
        while current >= 0x80
        {
            destination.add(cast(u8, current | 0x80))
            current >>= 7
        }

        destination.add(cast(u8, current))
    }

    private func varintWidth(value: u64)->u64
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

    private func ensureOutputCapacity(output: *Array!{u8}, additional: u64) fail
    {
        if additional > MaxDocumentBytes + TemporaryPrefixBytes or
           output.count > MaxDocumentBytes + TemporaryPrefixBytes - additional
        {
            fail SerializationError{"TagBin v2 document exceeds the document limit"}
        }
    }

    private func ensurePayloadCapacity(output: *Array!{u8}, payloadStart: u64, additional: u64) fail
    {
        let current = output.count - payloadStart
        if additional > MaxValueBytes or current > MaxValueBytes - additional
        {
            fail SerializationError{"TagBin v2 value exceeds the value limit"}
        }
    }

    private func appendBoundedVarint(output: *Array!{u8}, value: u64) fail
    {
        try ensureOutputCapacity(output, varintWidth(value))
        appendVarint(output, value)
    }

    private func appendValueBytes(output: *Array!{u8}, payloadStart: u64, bytes: const [..] u8) fail
    {
        try ensureOutputCapacity(output, bytes.count)
        try ensurePayloadCapacity(output, payloadStart, bytes.count)
        output.add(bytes)
    }

    private func readVarint(source: *ByteStream)->u64 fail
    {
        let start     = source.position()
        let value     = try source.readVarint()
        let width     = source.position() - start
        var expected  = 1_u64
        var remaining = value
        while remaining >= 0x80
        {
            expected  += 1
            remaining >>= 7
        }

        if width != expected
        {
            fail SerializationError{"TagBin v2 contains a noncanonical varint"}
        }

        return value
    }

    private func preserveNode(value: Value, kind: u8, payload: const [..] u8)->Value
    {
        var result = #move value
        if kind == 5 or kind == 6
        {
            var wire: Array!{u8}
            wire.add(kind)
            appendVarint(&wire, payload.count)
            wire.add(payload)
            result.setPreservedWire(wire.toSlice())
        }

        return #move result
    }

    private func reserveVarint(output: *Array!{u8}) fail
    {
        // Backpatch reservations are transient and bounded by the maximum nesting depth.
        if output.count > MaxDocumentBytes + TemporaryPrefixBytes - 10
        {
            fail SerializationError{"TagBin v2 document exceeds the document limit"}
        }

        var index = 0
        while index < 10
        {
            output.add(0)
            index += 1
        }
    }

    private func backpatchVarint(output: *Array!{u8}, offset: u64, payloadStart: u64, value: u64)
    {
        var prefix: [10]u8
        var width     = 0_u64
        var remaining = value
        while remaining >= 0x80
        {
            prefix[width] = cast(u8, remaining | 0x80)
            width         += 1
            remaining     >>= 7
        }

        prefix[width] = cast(u8, remaining)
        width         += 1

        const Reserved = 10_u64
        let payloadLength = output.count - payloadStart
        if width < Reserved
        {
            Memory.copyOverlapping(output.storage() + offset + width, output.storage() + payloadStart, payloadLength)
            output.count -= Reserved - width
        }

        Memory.copy(output.storage() + offset, &prefix, width)
    }

    private func writeRecordBody(output: *Array!{u8}, value: const *Value, state: *EncodeState, depth: u64, enclosingPayloadStart: u64 = Swag.U64.Max) fail
    {
        if value.count() > MaxItems
        {
            fail SerializationError{"TagBin v2 record exceeds the item limit"}
        }

        let fields = try value.recordFields()
        var order: Array!{EncodedEntry}
        for index in fields.count
        {
            if not fields[index].id
            {
                fail SerializationError{"TagBin v2 record field ID cannot be zero"}
            }

            order.add({id: fields[index].id, index: index})
        }

        order.sort(func(left, right: EncodedEntry)->s32 => left.id <=> right.id)

        try appendBoundedVarint(output, order.count)
        var previous = 0_u32
        for index in order.count
        {
            let field = &fields[order[index].index]
            if field.id == previous
            {
                fail SerializationError{"TagBin v2 record field IDs must be unique"}
            }

            previous = field.id
            try appendBoundedVarint(output, field.id)

            let lengthOffset = output.count
            try reserveVarint(output)
            let fieldStart = output.count
            try writeValue(output, &field.value, state, depth + 1)
            let wireLength = output.count - fieldStart
            if wireLength > MaxValueBytes
            {
                fail SerializationError{"TagBin v2 field value exceeds the value limit"}
            }

            backpatchVarint(output, lengthOffset, fieldStart, wireLength)
            if output.count > MaxDocumentBytes
            {
                fail SerializationError{"TagBin v2 document exceeds the document limit"}
            }

            if enclosingPayloadStart != Swag.U64.Max
            {
                try ensurePayloadCapacity(output, enclosingPayloadStart, 0)
            }
        }
    }

    private func writeValue(output: *Array!{u8}, value: const *Value, state: *EncodeState, depth: u64) fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
        }

        state.nodes += 1
        if state.nodes > MaxNodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        if value.hasPreservedWire()
        {
            let preserved = value.preservedWireBytes()
            try ensureOutputCapacity(output, preserved.count)
            output.add(preserved)
            return
        }

        var kind: u8
        switch value.valueKind()
        {
        case .Null:
            kind = 0

        case .Boolean:
            kind = expect value.asBool() ? 2 : 1

        case .Signed:
            kind = 3

        case .Unsigned:
            kind = 4

        case .Float32:
            kind = 5

        case .Float64:
            kind = 6

        case .Text:
            kind = 7

        case .Bytes:
            kind = 8

        case .Array:
            kind = 9

        case .Map:
            kind = 10

        case .Record:
            kind = 11

        case .Extension:
            kind = 12

        case .Opaque:
            kind = try value.getOpaqueKind()
            if kind < 13
            {
                fail SerializationError{"TagBin v2 opaque value kind is assigned"}
            }
        }

        try ensureOutputCapacity(output, 1)
        output.add(kind)
        let lengthOffset = output.count
        try reserveVarint(output)
        let payloadStart = output.count
        switch value.valueKind()
        {
        case .Null, .Boolean:
            output.add(cast(const [..] u8, ""))

        case .Signed:
            let signed = expect value.asS64()
            try appendBoundedVarint(output, (cast(u64, signed) << 1) ^ cast(u64, signed >> 63))

        case .Unsigned:
            try appendBoundedVarint(output, expect value.asU64())

        case .Float32:
            let bits = cast #bit (u32, expect value.asF32())
            try ensureOutputCapacity(output, 4)
            try ensurePayloadCapacity(output, payloadStart, 4)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(bits)

        case .Float64:
            let bits = cast #bit (u64, expect value.asF64())
            try ensureOutputCapacity(output, 8)
            try ensurePayloadCapacity(output, payloadStart, 8)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(bits)

        case .Text:
            let bytes = try value.textBytes()
            if bytes.count > MaxStringBytes or not Utf8.isValid(bytes)
            {
                fail SerializationError{"TagBin v2 text is invalid or exceeds the string limit"}
            }

            try appendValueBytes(output, payloadStart, bytes)

        case .Bytes:
            try appendValueBytes(output, payloadStart, try value.bytesView())

        case .Array:
            if value.count() > MaxItems
            {
                fail SerializationError{"TagBin v2 array exceeds the item limit"}
            }

            try appendBoundedVarint(output, value.count())
            try ensurePayloadCapacity(output, payloadStart, 0)
            let items = try value.arrayItems()
            for index in items.count
            {
                try writeValue(output, &items[index], state, depth + 1)
                try ensurePayloadCapacity(output, payloadStart, 0)
            }

        case .Map:
            if value.count() > MaxItems
            {
                fail SerializationError{"TagBin v2 map exceeds the item limit"}
            }

            let mapEntries      = try value.mapEntries()
            var entries: Array!{EncodedMapEntry}
            var order:   Array!{u64}
            var encodedKeyBytes = 0_u64
            for index in mapEntries.count
            {
                let entry = &mapEntries[index]
                var key: Array!{u8}
                try writeValue(&key, &entry.key, state, depth + 1)
                if key.count > MaxDocumentBytes - encodedKeyBytes
                {
                    fail SerializationError{"TagBin v2 encoded map keys exceed the document limit"}
                }

                encodedKeyBytes += key.count
                entries.add({key: #move key, index: index})
                order.add(index)
            }

            order.sort(func|entries = &entries|(left, right: u64)->s32 => compareBytes(entries[left].key.toSlice(), entries[right].key.toSlice()))
            try appendBoundedVarint(output, value.count())
            var previousIndex = 0_u64
            var hasPrevious   = false
            for index in order.count
            {
                let entry = &entries[order[index]]
                if hasPrevious and compareBytes(entries[previousIndex].key.toSlice(), entry.key.toSlice()) == 0
                {
                    fail SerializationError{"TagBin v2 map contains duplicate encoded keys"}
                }

                try appendValueBytes(output, payloadStart, entry.key.toSlice())
                previousIndex = order[index]
                hasPrevious   = true
                let mapEntry = &mapEntries[entry.index]
                try writeValue(output, &mapEntry.value, state, depth + 1)
                try ensurePayloadCapacity(output, payloadStart, 0)
            }

        case .Record:
            let typeId = try value.getTypeId()
            try ensureOutputCapacity(output, 16)
            output.add(typeId.bytes)
            try appendBoundedVarint(output, try value.getSchemaVersion())
            try writeRecordBody(output, value, state, depth, payloadStart)

        case .Extension:
            let typeId = try value.getTypeId()
            try ensureOutputCapacity(output, 16)
            output.add(typeId.bytes)
            try appendBoundedVarint(output, try value.getSchemaVersion())
            try appendValueBytes(output, payloadStart, try value.extensionPayload().toSlice())

        case .Opaque:
            try appendValueBytes(output, payloadStart, try value.opaquePayload().toSlice())
        }

        let payloadLength = output.count - payloadStart
        if payloadLength > MaxValueBytes
        {
            fail SerializationError{"TagBin v2 value exceeds the value limit"}
        }

        backpatchVarint(output, lengthOffset, payloadStart, payloadLength)
    }

    private func decodeRecordBody(stream: *ByteStream, state: *DecodeState, depth: u64, typeId: Guid128, schemaVersion: u32)->Value fail
    {
        let count = try readVarint(stream)
        if count > MaxItems or count > (stream.length() - stream.position()) / 4
        {
            fail SerializationError{"TagBin v2 record count or framing is invalid"}
        }

        var result = try Value.record(typeId, schemaVersion)
        try result.reserveRecordFields(count)
        var previous = 0_u64
        var index    = 0_u64
        while index < count
        {
            let id     = try readVarint(stream)
            let length = try readVarint(stream)
            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > MaxValueBytes or
               length > stream.length() - stream.position()
            {
                fail SerializationError{"TagBin v2 record field framing is invalid"}
            }

            previous = id
            let fieldBytes = stream.remainingBytes()[until length]
            stream.advance(length)
            var fieldStream = ByteStream.openRead(fieldBytes)
            var field       = try decodeValue(&fieldStream, state, depth + 1)
            if fieldStream.position() != fieldStream.length()
            {
                fail SerializationError{"TagBin v2 field contains trailing value bytes"}
            }

            try result.addFieldMove(cast(u32, id), #move field)
            index += 1
        }

        return result
    }

    private func decodeValue(stream: *ByteStream, state: *DecodeState, depth: u64)->Value fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
        }

        state.nodes += 1
        if state.nodes > MaxNodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        let kind   = stream.readU8()
        let length = try readVarint(stream)
        if length > MaxValueBytes or length > stream.length() - stream.position()
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        let payload = stream.remainingBytes()[until length]
        stream.advance(length)
        var input = ByteStream.openRead(payload)
        switch kind
        {
        case 0:
            if length
            {
                fail SerializationError{"TagBin v2 null payload must be empty"}
            }

            return preserveNode(Value.nullValue(), kind, payload)

        case 1, 2:
            if length
            {
                fail SerializationError{"TagBin v2 boolean payload must be empty"}
            }

            return preserveNode(Value.fromBool(kind == 2), kind, payload)

        case 3:
            let encoded = try readVarint(&input)
            if input.position() != length
            {
                fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
            }

            let decoded = cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
            return preserveNode(Value.fromS64(decoded), kind, payload)

        case 4:
            let decoded = try readVarint(&input)
            if input.position() != length
            {
                fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
            }

            return preserveNode(Value.fromU64(decoded), kind, payload)

        case 5:
            if length != 4
            {
                fail SerializationError{"TagBin v2 binary32 payload must contain four bytes"}
            }

            let bits = try input.readLittleEndian!{u32}()
            return preserveNode(Value.fromF32(cast #bit (f32, bits)), kind, payload)

        case 6:
            if length != 8
            {
                fail SerializationError{"TagBin v2 binary64 payload must contain eight bytes"}
            }

            let bits = try input.readLittleEndian!{u64}()
            return preserveNode(Value.fromF64(cast #bit (f64, bits)), kind, payload)

        case 7:
            if length > MaxStringBytes or not Utf8.isValid(payload)
            {
                fail SerializationError{"TagBin v2 text is invalid or exceeds the string limit"}
            }

            return preserveNode(try Value.fromText(cast(string, payload)), kind, payload)

        case 8:
            return preserveNode(Value.fromBytes(payload), kind, payload)

        case 9:
            let count = try readVarint(&input)
            if count > MaxItems or count > (input.length() - input.position()) / 2
            {
                fail SerializationError{"TagBin v2 array count or framing is invalid"}
            }

            var result = Value.array()
            try result.reserveArrayItems(count)
            var index = 0_u64
            while index < count
            {
                var item = try decodeValue(&input, state, depth + 1)
                try result.appendMove(#move item)
                index += 1
            }

            if input.position() != length
            {
                fail SerializationError{"TagBin v2 array payload has trailing bytes"}
            }

            return preserveNode(result, kind, payload)

        case 10:
            let count = try readVarint(&input)
            if count > MaxItems or count > (input.length() - input.position()) / 4
            {
                fail SerializationError{"TagBin v2 map count or framing is invalid"}
            }

            var result = Value.map()
            try result.reserveMapEntries(count)
            var previousKeyStart  = 0_u64
            var previousKeyLength = 0_u64
            var hasPreviousKey    = false
            var index = 0_u64
            while index < count
            {
                let keyStart  = input.position()
                var key       = try decodeValue(&input, state, depth + 1)
                let keyLength = input.position() - keyStart
                if hasPreviousKey
                {
                    let previousKey = payload[previousKeyStart until previousKeyStart + previousKeyLength]
                    let currentKey  = payload[keyStart until keyStart + keyLength]
                    let order       = compareBytes(previousKey, currentKey)
                    if order >= 0
                    {
                        fail SerializationError{"TagBin v2 map keys are duplicate or unsorted"}
                    }
                }

                previousKeyStart  = keyStart
                previousKeyLength = keyLength
                hasPreviousKey    = true
                var item = try decodeValue(&input, state, depth + 1)
                try result.addEntryMove(#move key, #move item)
                index += 1
            }

            if input.position() != length
            {
                fail SerializationError{"TagBin v2 map payload has trailing bytes"}
            }

            return preserveNode(result, kind, payload)

        case 11:
            if length < 16
            {
                fail SerializationError{"TagBin v2 nested record header is truncated"}
            }

            var typeId: Guid128
            Memory.copy(&typeId.bytes, payload.buffer, 16)
            input.advance(16)
            let version = try readVarint(&input)
            if version > Swag.U32.Max
            {
                fail SerializationError{"TagBin v2 schema version exceeds u32"}
            }

            return preserveNode(try decodeRecordBody(&input, state, depth, typeId, cast(u32, version)), kind, payload)

        case 12:
            if length < 16
            {
                fail SerializationError{"TagBin v2 extension header is truncated"}
            }

            var typeId: Guid128
            Memory.copy(&typeId.bytes, payload.buffer, 16)
            input.advance(16)
            let version = try readVarint(&input)
            if version > Swag.U32.Max
            {
                fail SerializationError{"TagBin v2 schema version exceeds u32"}
            }

            return preserveNode(try Value.extension(typeId, cast(u32, version), input.remainingBytes()), kind, payload)

        default:
            return preserveNode(try Value.opaque(kind, payload), kind, payload)
        }
    }

    // Encodes a root record as a canonical 48-byte TagBin v2 document.
    //
    // The returned [[Core.Array]] owns the complete document. Records use ascending stable
    // field IDs, maps use encoded-key byte order, and all varints use shortest form. Numeric
    // payloads use little-endian bytes. Inputs exceeding the format limits fail with
    // [[Core.Errors.SerializationError]].
    public func encode(root: const *Value)->Array!{u8} fail
    {
        if root.valueKind() != .Record
        {
            fail SerializationError{"TagBin v2 root must be a record"}
        }

        let typeId  = try root.getTypeId()
        let version = try root.getSchemaVersion()
        var state:  EncodeState
        var result: #returntype
        result.add("SWAGTB2\0")
        var header = ByteStream.openWrite(&result)
        header.setPosition(result.count)
        header.writeLittleEndian(2_u16)
        header.writeLittleEndian(0_u16)
        header.writeLittleEndian(0_u32)
        result.add(typeId.bytes)
        header = ByteStream.openWrite(&result)
        header.setPosition(result.count)
        header.writeLittleEndian(version)
        header.writeLittleEndian(0_u64)
        header.writeLittleEndian(0_u32)
        let payloadStart = result.count
        try writeRecordBody(&result, root, &state, 0)
        let payloadLength = result.count - payloadStart
        if payloadLength > MaxDocumentBytes - HeaderSize
        {
            fail SerializationError{"TagBin v2 document exceeds the document limit"}
        }

        header.setPosition(36)
        header.writeLittleEndian(payloadLength)
        header.writeLittleEndian(Hash.crc32c(result.toSlice()[HeaderSize until result.count]))
        return result
    }

    // Decodes one complete TagBin v2 document into a generic typed record value.
    //
    // The input slice is borrowed only for this call. Decoding validates the envelope, CRC-32C,
    // UTF-8, canonical varints, sorted unique record fields and map keys, and resource limits.
    // Unsupported versions, malformed or truncated input, and limit violations fail with
    // [[Core.Errors.SerializationError]]. Untouched fields re-encode byte-for-byte; floating-point
    // values keep their original bit patterns and unknown kinds/extensions keep their payloads.
    public func decode(bytes: const [..] u8)->Value fail
    {
        if bytes.count < HeaderSize or bytes.count > MaxDocumentBytes
        {
            fail SerializationError{"TagBin v2 document length is invalid"}
        }

        if not Slice.equals(bytes[until 8], "SWAGTB2\0")
        {
            fail SerializationError{"TagBin v2 magic is invalid"}
        }

        var stream = ByteStream.openRead(bytes)
        stream.advance(8)
        let major = try stream.readLittleEndian!{u16}()
        let minor = try stream.readLittleEndian!{u16}()
        let flags = try stream.readLittleEndian!{u32}()
        if major != 2 or minor > 0 or flags
        {
            fail SerializationError{"TagBin v2 version or flags are unsupported"}
        }

        var typeId: Guid128
        Memory.copy(&typeId.bytes, bytes.buffer + 16, 16)
        if typeId.isNull()
        {
            fail SerializationError{"TagBin v2 root type ID cannot be null"}
        }

        stream.advance(16)
        let version       = try stream.readLittleEndian!{u32}()
        let payloadLength = try stream.readLittleEndian!{u64}()
        let checksum      = try stream.readLittleEndian!{u32}()
        if payloadLength != stream.length() - stream.position()
        {
            fail SerializationError{"TagBin v2 payload length does not match the document"}
        }

        let payload = stream.remainingBytes()
        if Hash.crc32c(payload) != checksum
        {
            fail SerializationError{"TagBin v2 payload checksum does not match"}
        }

        var payloadStream = ByteStream.openRead(payload)
        var state: DecodeState
        let result        = try decodeRecordBody(&payloadStream, &state, 0, typeId, version)
        if payloadStream.position() != payloadStream.length()
        {
            fail SerializationError{"TagBin v2 root payload contains trailing bytes"}
        }

        return result
    }
}
