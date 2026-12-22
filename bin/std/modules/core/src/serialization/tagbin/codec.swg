#global public
#global namespace Serialization

using Core.Errors

// Encodes and decodes TagBin documents and their generic values.
//
// TagBin uses stable nonzero UUID type IDs, stable field IDs, length-delimited values,
// canonical varints, UTF-8 text, and CRC-32C document checksums. The memory API validates
// complete documents and preserves the original bytes of values that are relayed unchanged.
namespace TagBin
{
    // Checks whether the first eight bytes match the TagBin signature.
    public func hasSignature(bytes: [..] const u8)->bool
    {
        return bytes.count >= 8 and Slice.equals(bytes[until 8], "SWAGTB2\0")
    }

    #[Swag.NoDoc]
    public const HeaderSize = 48_u64
    #[Swag.NoDoc]
    public const MaxDocumentBytes = 256_u64 * 1024 * 1024
    #[Swag.NoDoc]
    public const MaxValueBytes = 64_u64 * 1024 * 1024
    #[Swag.NoDoc]
    public const MaxStringBytes = 16_u64 * 1024 * 1024
    #[Swag.NoDoc]
    public const MaxItems = 1_000_000_u64
    #[Swag.NoDoc]
    public const MaxNodes = 4_000_000_u64
    #[Swag.NoDoc]
    public const MaxDecodedAllocationBytes = 512_u64 * 1024 * 1024
    #[Swag.NoDoc]
    public const MaxDepth = 128_u64
    #[Swag.NoDoc]
    public const TemporaryPrefixBytes = (MaxDepth * 2 + 1) * 10
    #[Swag.NoDoc]
    public const PackedArrayKind = 14_u8
    #[Swag.NoDoc]
    public const PackedBool = 0_u8
    #[Swag.NoDoc]
    public const PackedSigned = 1_u8
    #[Swag.NoDoc]
    public const PackedUnsigned = 2_u8
    #[Swag.NoDoc]
    public const PackedFloat32 = 3_u8
    #[Swag.NoDoc]
    public const PackedFloat64 = 4_u8
    #[Swag.NoDoc]
    public const PackedText = 5_u8
    #[Swag.NoDoc]
    public const PackedUnsupported = 0xFF_u8

    private struct DecodeState
    {
        nodes:              u64
        maxNodes:           u64 = MaxNodes
        allocationBytes:    u64
        maxAllocationBytes: u64 = MaxDecodedAllocationBytes
    }

    private struct EncodeState
    {
        nodes:    u64
        maxNodes: u64 = MaxNodes
    }

    // Charge twice the requested bytes plus a fixed per-allocation allowance. This
    // intentionally overcounts payload/capacity requests to cover allocator metadata
    // and modest capacity rounding without pretending to know runtime heap overhead.
    private func chargeDecodedAllocation(state: *DecodeState, requestedBytes: u64) fail
    {
        try chargeDecodedAllocationBudget(ref state.allocationBytes, requestedBytes, state.maxAllocationBytes)
    }

    // Shared by the direct reflected reader and unknown-value validator so every
    // allocation in a document consumes the same conservative budget.
    internal func chargeDecodedAllocationBudget(allocationBytes: *u64, requestedBytes: u64, maxAllocationBytes: u64 = MaxDecodedAllocationBytes) fail
    {
        const AllocationOverheadBytes = 64_u64
        if requestedBytes > (Swag.U64.Max - AllocationOverheadBytes) / 2
        {
            fail SerializationError{"TagBin decoded allocation budget exceeded"}
        }

        let charge = requestedBytes * 2 + AllocationOverheadBytes
        if deref allocationBytes > maxAllocationBytes or
           charge > maxAllocationBytes - deref allocationBytes
        {
            fail SerializationError{"TagBin decoded allocation budget exceeded"}
        }

        deref allocationBytes += charge
    }

    private func chargeDecodedElements(state: *DecodeState, count, elementSize: u64) fail
    {
        if elementSize and count > Swag.U64.Max / elementSize
        {
            fail SerializationError{"TagBin decoded allocation budget exceeded"}
        }

        try chargeDecodedAllocation(state, count * elementSize)
    }

    private struct EncodedEntry
    {
        id:    u32
        index: u64
    }

    // A map key and the position of its entry. `bytes` is the text of a text key, and the encoded
    // key node otherwise.
    private struct MapKey
    {
        bytes: [..] const u8
        index: u64
    }

    private func compareBytes(left, right: [..] const u8)->s32
    {
        let common = Math.min(left.count, right.count)
        let order  = common ? Memory.compare(left.buffer, right.buffer, common) : 0
        return order != 0 ? order : left.count <=> right.count
    }

    // Compares the wire bytes of two varints.
    private func compareEncodedVarints(left, right: u64)->s32
    {
        if left < 0x80 and right < 0x80
        {
            return left <=> right
        }

        var leftBytes, rightBytes: [MaxVarintBytes] u8
        let leftWidth  = putVarint(cast([*] u8, ref leftBytes), left)
        let rightWidth = putVarint(cast([*] u8, ref rightBytes), right)
        return compareBytes(leftBytes[until leftWidth], rightBytes[until rightWidth])
    }

    // Orders text keys as their encoded nodes, which hold the same kind, the length, then the text.
    private func compareTextKeys(left, right: MapKey)->s32
    {
        let order = compareEncodedVarints(left.bytes.count, right.bytes.count)
        return order != 0 ? order : compareBytes(left.bytes, right.bytes)
    }

    private func compareEncodedKeys(left, right: MapKey)->s32 => compareBytes(left.bytes, right.bytes)

    private func appendVarint(output: *Array!{u8}, value: u64)
    {
        if value < 0x80
        {
            output.add(cast(u8, value))
            return
        }

        // One growth check for the whole varint instead of one per byte.
        discard putVarint(output.emplaceAddress(cast(u32, varintWidth(value))), value)
    }

    #[Swag.Inline]
    private func ensureOutputCapacity(output: *Array!{u8}, additional: u64) fail
    {
        if additional > MaxDocumentBytes + TemporaryPrefixBytes or
           output.count > MaxDocumentBytes + TemporaryPrefixBytes - additional
        {
            fail SerializationError{"TagBin document exceeds the document limit"}
        }
    }

    #[Swag.Inline]
    private func ensurePayloadCapacity(output: *Array!{u8}, payloadStart: u64, additional: u64) fail
    {
        let current = output.count - payloadStart
        if additional > MaxValueBytes or current > MaxValueBytes - additional
        {
            fail SerializationError{"TagBin value exceeds the value limit"}
        }
    }

    private func appendBoundedVarint(output: *Array!{u8}, value: u64) fail
    {
        try ensureOutputCapacity(output, varintWidth(value))
        appendVarint(output, value)
    }

    private func appendValueHeader(output: *Array!{u8}, kind: u8, payloadLength: u64) fail
    {
        if payloadLength > MaxValueBytes
        {
            fail SerializationError{"TagBin value exceeds the value limit"}
        }

        try ensureOutputCapacity(output, 1 + varintWidth(payloadLength))
        output.add(kind)
        appendVarint(output, payloadLength)
    }

    private func appendValueBytes(output: *Array!{u8}, payloadStart: u64, bytes: [..] const u8) fail
    {
        try ensureOutputCapacity(output, bytes.count)
        try ensurePayloadCapacity(output, payloadStart, bytes.count)
        output.add(bytes)
    }

    private func appendPayloadVarint(output: *Array!{u8}, payloadStart, value: u64) fail
    {
        let width = varintWidth(value)
        try ensureOutputCapacity(output, width)
        try ensurePayloadCapacity(output, payloadStart, width)
        appendVarint(output, value)
    }

    private func appendLittleEndian!{T}(output: *Array!{u8}, value: T) fail
    {
        try ensureOutputCapacity(output, #sizeof(T))
        var stream = ByteStream.openWrite(output)
        stream.setPosition(output.count)
        stream.writeLittleEndian(value)
    }

    // Writes scalars with known payload lengths; compound values keep the backpatch path.
    private func writeScalarValue(output: *Array!{u8}, value: *const Value)->bool fail
    {
        switch value.valueKind()
        {
        case .Null:
            try appendValueHeader(output, 0, 0)

        case .Boolean:
            try appendValueHeader(output, value.scalarBooleanValue() ? 2 : 1, 0)

        case .Signed:
            let code = zigzag(value.scalarSignedValue())
            try appendValueHeader(output, 3, varintWidth(code))
            try appendBoundedVarint(output, code)

        case .Unsigned:
            let unsigned = value.scalarUnsignedValue()
            try appendValueHeader(output, 4, varintWidth(unsigned))
            try appendBoundedVarint(output, unsigned)

        case .Float32:
            try appendValueHeader(output, 5, 4)
            try appendLittleEndian(output, value.scalarFloat32Bits())

        case .Float64:
            try appendValueHeader(output, 6, 8)
            try appendLittleEndian(output, value.scalarFloat64Bits())

        case .Text:
            let bytes = try value.textBytes()
            if bytes.count > MaxStringBytes
            {
                fail SerializationError{"TagBin text exceeds the string limit"}
            }

            try appendValueHeader(output, 7, bytes.count)
            try appendValueBytes(output, output.count, bytes)

        case .Bytes:
            let bytes = try value.bytesView()
            try appendValueHeader(output, 8, bytes.count)
            try appendValueBytes(output, output.count, bytes)

        default:
            return false
        }

        return true
    }

    // Returns the packed subtype of an array value, or `PackedUnsupported` when its items have
    // different kinds or must keep the plain sequence form they were read from.
    private func packedArraySubtype(value: *const Value)->u8 fail
    {
        if not value.count() or value.hasLegacyArrayEncoding()
        {
            return PackedUnsupported
        }

        switch value.packedArrayItemKind()
        {
        case .Boolean:  return PackedBool
        case .Signed:   return PackedSigned
        case .Unsigned: return PackedUnsigned
        case .Float32:  return PackedFloat32
        case .Float64:  return PackedFloat64
        case .Text:     return PackedText
        default:        return PackedUnsupported
        }
    }

    // Adds room for `count` payload bytes and returns their address.
    private func extendPayload(output: *Array!{u8}, payloadStart, count: u64)->[*] u8 fail
    {
        try ensureOutputCapacity(output, count)
        try ensurePayloadCapacity(output, payloadStart, count)
        return output.emplaceAddress(cast(u32, count))
    }

    // Charges the items of a packed array found at `depth` to the document limits.
    private func chargePackedItems!{T}(state: *T, count, depth: u64) fail
    {
        if depth + 1 > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        if state.nodes > state.maxNodes or count > state.maxNodes - state.nodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        state.nodes += count
    }

    private func writePackedArrayPayload(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth, payloadStart: u64, subtype: u8) fail
    {
        let count = value.count()
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin packed array count is invalid"}
        }

        try chargePackedItems(state, count, depth)

        try appendValueBytes(output, payloadStart, [subtype])
        try appendPayloadVarint(output, payloadStart, count)

        // `packedArraySubtype` checked that every item has the subtype's kind, so the loops below
        // read the payload fields directly.
        let items = try value.arrayItems()
        switch subtype
        {
        case PackedBool:
            let byteCount   = (count + 7) / 8
            let destination = try extendPayload(output, payloadStart, byteCount)
            for byteIndex in byteCount
            {
                let first  = byteIndex * 8
                var packed = 0_u32
                for index in first until Math.min(first + 8, count)
                {
                    packed |= cast(u32, items[index].scalarBooleanValue()) << cast(u32, index - first)
                }

                destination[byteIndex] = cast(u8, packed)
            }

        case PackedSigned:
            for ref item in items
            {
                try appendPayloadVarint(output, payloadStart, zigzag(item.scalarSignedValue()))
            }

        case PackedUnsigned:
            for ref item in items
            {
                try appendPayloadVarint(output, payloadStart, item.scalarUnsignedValue())
            }

        case PackedFloat32:
            let destination = try extendPayload(output, payloadStart, count * 4)
            for ref item, index in items
            {
                var bits = Math.nativeToLittleEndian(item.scalarFloat32Bits())
                Memory.copy(destination + index * 4, ref bits, 4)
            }

        case PackedFloat64:
            let destination = try extendPayload(output, payloadStart, count * 8)
            for ref item, index in items
            {
                var bits = Math.nativeToLittleEndian(item.scalarFloat64Bits())
                Memory.copy(destination + index * 8, ref bits, 8)
            }

        case PackedText:
            for ref item in items
            {
                let bytes = try item.textBytes()
                if bytes.count > MaxStringBytes
                {
                    fail SerializationError{"TagBin packed text exceeds the string limit"}
                }

                try appendPayloadVarint(output, payloadStart, bytes.count)
                try appendValueBytes(output, payloadStart, bytes)
            }

        default:
            fail SerializationError{"TagBin packed array subtype is unsupported"}
        }

        try ensurePayloadCapacity(output, payloadStart, 0)
    }

    // Leaves room for a length known only once its payload is written.
    private func reserveVarint(output: *Array!{u8}) fail
    {
        // Backpatch reservations are transient and bounded by the maximum nesting depth.
        if output.count > MaxDocumentBytes + TemporaryPrefixBytes - MaxVarintBytes
        {
            fail SerializationError{"TagBin document exceeds the document limit"}
        }

        discard output.emplaceAddress(cast(u32, MaxVarintBytes))
    }

    // Writes at `offset` the length of the payload that starts at `payloadStart` and ends the
    // output, and moves the payload next to it.
    private func backpatchVarint(output: *Array!{u8}, offset, payloadStart: u64)
    {
        let payloadLength = output.count - payloadStart
        let width         = putVarint(output.storage() + offset, payloadLength)
        let unused        = payloadStart - offset - width
        if unused
        {
            Memory.copyOverlapping(output.storage() + offset + width, output.storage() + payloadStart, payloadLength)
            output.count -= unused
        }
    }

    // Reads a varint from a stream and moves past it.
    private func readStreamVarint(stream: *ByteStream)->u64 fail
    {
        var cursor: u64
        let value = try readVarint(stream.remainingBytes(), ref cursor)
        stream.advance(cursor)
        return value
    }

    private func writeRecordBody(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth: u64, enclosingPayloadStart: u64 = Swag.U64.Max) fail
    {
        if value.count() > MaxItems
        {
            fail SerializationError{"TagBin record exceeds the item limit"}
        }

        let fields     = try value.recordFields()
        var isSorted   = true
        var previousId = 0_u32
        for index in fields.count
        {
            if not fields[index].id
            {
                fail SerializationError{"TagBin record field ID cannot be zero"}
            }

            if index and fields[index].id <= previousId
            {
                isSorted = false
            }

            previousId = fields[index].id
        }

        var order: Array!{EncodedEntry}
        if not isSorted
        {
            for index in fields.count
            {
                order.add({id: fields[index].id, index: index})
            }

            order.sort(func(left, right: EncodedEntry)->s32 => left.id <=> right.id)
        }

        try appendBoundedVarint(output, fields.count)
        var previous = 0_u32
        for index in fields.count
        {
            let fieldIndex = isSorted ? index : order[index].index
            let field      = ref fields[fieldIndex]
            if field.id == previous
            {
                fail SerializationError{"TagBin record field IDs must be unique"}
            }

            previous = field.id
            try appendBoundedVarint(output, field.id)

            let lengthOffset = output.count
            try reserveVarint(output)
            let fieldStart = output.count
            try writeValue(output, ref field.value, state, depth + 1)
            let wireLength = output.count - fieldStart
            if wireLength > MaxValueBytes
            {
                fail SerializationError{"TagBin field value exceeds the value limit"}
            }

            backpatchVarint(output, lengthOffset, fieldStart)
            if output.count > MaxDocumentBytes
            {
                fail SerializationError{"TagBin document exceeds the document limit"}
            }

            if enclosingPayloadStart != Swag.U64.Max
            {
                try ensurePayloadCapacity(output, enclosingPayloadStart, 0)
            }
        }
    }

    private func appendSchemaId(output: *Array!{u8}, value: *const Value) fail
    {
        let typeId = try value.getTypeId()
        try ensureOutputCapacity(output, #sizeof(Guid128))
        output.add(typeId.bytes)
        try appendBoundedVarint(output, try value.getSchemaVersion())
    }

    // Writes the entries of a map in the byte order of their encoded keys.
    private func writeMapBody(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth, payloadStart: u64) fail
    {
        let entries = try value.mapEntries()
        var isText  = true
        for ref entry in entries where entry.key.valueKind() != .Text
        {
            isText = false
            break
        }

        // Text keys sort without being encoded first.
        var encodedKeys: Array!{u8}
        var keys:        Array!{MapKey}
        keys.reserve(entries.count)
        if isText
        {
            for ref entry, index in entries
            {
                keys.add({bytes: try entry.key.textBytes(), index: index})
            }
        }
        else
        {
            // The end of each key, because the slices are stable only once every key is encoded.
            var ends: Array!{u64}
            ends.reserve(entries.count)
            for ref entry in entries
            {
                try writeValue(ref encodedKeys, ref entry.key, state, depth + 1)
                if encodedKeys.count > MaxDocumentBytes
                {
                    fail SerializationError{"TagBin encoded map keys exceed the document limit"}
                }

                ends.add(encodedKeys.count)
            }

            var start: u64
            for end, index in ends
            {
                keys.add({bytes: encodedKeys.toSlice()[start until end], index: index})
                start = end
            }
        }

        let compare = isText ? ref compareTextKeys : ref compareEncodedKeys
        if not Slice.isSorted(keys.toSlice(), compare)
        {
            keys.sort(compare)
        }

        try appendBoundedVarint(output, entries.count)
        for key, index in keys
        {
            if index and compare(keys[index - 1], key) == 0
            {
                fail SerializationError{"TagBin map contains duplicate encoded keys"}
            }

            let entry = ref entries[key.index]
            if isText
            {
                try writeValue(output, ref entry.key, state, depth + 1)
                try ensurePayloadCapacity(output, payloadStart, 0)
            }
            else
            {
                try appendValueBytes(output, payloadStart, key.bytes)
            }

            try writeValue(output, ref entry.value, state, depth + 1)
            try ensurePayloadCapacity(output, payloadStart, 0)
        }
    }

    private func writeValue(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth: u64) fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        state.nodes += 1
        if state.nodes > state.maxNodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        if value.hasLegacyArrayEncoding() and (value.count() > MaxItems or depth + 1 > MaxDepth)
        {
            fail SerializationError{"TagBin preserved array exceeds item or depth limits"}
        }

        if try writeScalarValue(output, value)
        {
            return
        }

        var kind: u8
        switch value.valueKind()
        {
        case .Array:
            kind = try packedArraySubtype(value) != PackedUnsupported ? PackedArrayKind : 9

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
                fail SerializationError{"TagBin opaque value kind is assigned"}
            }

        default:
            fail SerializationError{"TagBin value kind is unsupported"}
        }

        try ensureOutputCapacity(output, 1)
        output.add(kind)
        let lengthOffset = output.count
        try reserveVarint(output)
        let payloadStart = output.count
        switch value.valueKind()
        {
        case .Array:
            if value.count() > MaxItems
            {
                fail SerializationError{"TagBin array exceeds the item limit"}
            }

            if kind == PackedArrayKind
            {
                try writePackedArrayPayload(output, value, state, depth, payloadStart, try packedArraySubtype(value))
            }
            else
            {
                try appendBoundedVarint(output, value.count())
                try ensurePayloadCapacity(output, payloadStart, 0)
                for ref item in try value.arrayItems()
                {
                    try writeValue(output, item, state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                }
            }

        case .Map:
            if value.count() > MaxItems
            {
                fail SerializationError{"TagBin map exceeds the item limit"}
            }

            try writeMapBody(output, value, state, depth, payloadStart)

        case .Record:
            try appendSchemaId(output, value)
            try writeRecordBody(output, value, state, depth, payloadStart)

        case .Extension:
            try appendSchemaId(output, value)
            try appendValueBytes(output, payloadStart, try value.extensionPayload().toSlice())

        case .Opaque:
            let payload = try value.opaquePayload().toSlice()
            if kind == PackedArrayKind
            {
                var packedInput = ByteStream.openRead(payload)
                if packedInput.length() < 2
                {
                    fail SerializationError{"TagBin opaque packed array header is truncated"}
                }

                let subtype = packedInput.readU8()
                if subtype <= PackedText
                {
                    fail SerializationError{"TagBin opaque packed subtype is assigned"}
                }

                let count = try readStreamVarint(ref packedInput)
                if not count or count > MaxItems
                {
                    fail SerializationError{"TagBin opaque packed array count is invalid"}
                }

                try chargePackedItems(state, count, depth)
            }

            try appendValueBytes(output, payloadStart, payload)

        default:
            break
        }

        let payloadLength = output.count - payloadStart
        if payloadLength > MaxValueBytes
        {
            fail SerializationError{"TagBin value exceeds the value limit"}
        }

        backpatchVarint(output, lengthOffset, payloadStart)
    }

    // Returns the number of bytes left in `stream`.
    private func unreadBytes(stream: *ByteStream)->u64 => stream.length() - stream.position()

    private func decodeRecordBody(stream: *ByteStream, state: *DecodeState, depth: u64, typeId: Guid128, schemaVersion: u32)->Value fail
    {
        let count = try readStreamVarint(stream)
        if count > MaxItems or count > unreadBytes(stream) / 4
        {
            fail SerializationError{"TagBin record count or framing is invalid"}
        }

        try chargeDecodedElements(state, count, #sizeof(ValueField))
        var result = try Value.record(typeId, schemaVersion)
        try result.reserveRecordFields(count)
        var previous: u64
        for count
        {
            let id     = try readStreamVarint(stream)
            let length = try readStreamVarint(stream)
            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > MaxValueBytes or
               length > unreadBytes(stream)
            {
                fail SerializationError{"TagBin record field framing is invalid"}
            }

            previous = id
            var fieldStream = ByteStream.openRead(stream.remainingBytes()[until length])
            var field       = try decodeValue(ref fieldStream, state, depth + 1)
            if unreadBytes(ref fieldStream)
            {
                fail SerializationError{"TagBin field contains trailing value bytes"}
            }

            stream.advance(length)
            try result.appendSortedFieldMove(cast(u32, id), #move field)
        }

        return result
    }

    private func decodePackedArray(state: *DecodeState, depth: u64, payload: [..] const u8)->Value fail
    {
        if not payload.count
        {
            fail SerializationError{"TagBin packed array header is truncated"}
        }

        let subtype = payload[0]
        var cursor  = 1_u64
        let count   = try readVarint(payload, ref cursor)
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin packed array count is invalid"}
        }

        try chargePackedItems(state, count, depth)
        if subtype > PackedText
        {
            // Validate the shared header and budgets, then retain future item payloads opaquely.
            try chargeDecodedAllocation(state, payload.count)
            return try Value.opaque(PackedArrayKind, payload)
        }

        const ItemKinds = [ValueKind.Boolean, .Signed, .Unsigned, .Float32, .Float64, .Text]
        try chargeDecodedElements(state, count, #sizeof(Value))
        var result = Value.array()
        try result.reservePackedArrayItems(count, ItemKinds[subtype])

        let items = payload[cursor until payload.count]
        cursor = 0
        switch subtype
        {
        case PackedBool:
            if items.count != (count + 7) / 8
            {
                fail SerializationError{"TagBin packed boolean array length is invalid"}
            }

            let usedBits = cast(u32, count % 8)
            if usedBits and items[items.count - 1] >> usedBits != 0
            {
                fail SerializationError{"TagBin packed boolean array has nonzero padding bits"}
            }

            for index in count
            {
                result.appendBoolItem((items[index / 8] >> cast(u32, index % 8)) & 1 != 0)
            }

            cursor = items.count

        case PackedSigned:
            for count
            {
                result.appendSignedItem(unzigzag(try readVarint(items, ref cursor)))
            }

        case PackedUnsigned:
            for count
            {
                result.appendUnsignedItem(try readVarint(items, ref cursor))
            }

        case PackedFloat32:
            if count * 4 != items.count
            {
                fail SerializationError{"TagBin packed binary32 array length is invalid"}
            }

            var stream = ByteStream.openRead(items)
            for count
            {
                result.appendFloat32BitsItem(try stream.readLittleEndian!{u32}())
            }

            cursor = items.count

        case PackedFloat64:
            if count * 8 != items.count
            {
                fail SerializationError{"TagBin packed binary64 array length is invalid"}
            }

            var stream = ByteStream.openRead(items)
            for count
            {
                result.appendFloat64BitsItem(try stream.readLittleEndian!{u64}())
            }

            cursor = items.count

        case PackedText:
            for count
            {
                let length = try readVarint(items, ref cursor)
                if length > MaxStringBytes or length > items.count - cursor
                {
                    fail SerializationError{"TagBin packed text length is invalid"}
                }

                let bytes = items[cursor until cursor + length]
                if not fastIsValidText(bytes)
                {
                    fail SerializationError{"TagBin packed text is invalid UTF-8"}
                }

                try chargeDecodedAllocation(state, length)
                result.appendValidatedTextItem(cast(string, bytes))
                cursor += length
            }

        default:
            fail SerializationError{"TagBin packed array subtype is unsupported"}
        }

        if cursor != items.count
        {
            fail SerializationError{"TagBin packed array payload contains trailing bytes"}
        }

        return result
    }

    private func decodeSequence(state: *DecodeState, depth: u64, payload: [..] const u8)->Value fail
    {
        var input = ByteStream.openRead(payload)
        let count = try readStreamVarint(ref input)
        if count > MaxItems or count > unreadBytes(ref input) / 2
        {
            fail SerializationError{"TagBin array count or framing is invalid"}
        }

        var result = Value.array()
        try chargeDecodedElements(state, count, #sizeof(Value))
        try result.reserveArrayItems(count)
        var itemKind      = ValueKind.Null
        var itemKindState = 0_u8
        for index in count
        {
            var item = try decodeValue(ref input, state, depth + 1)
            let kind = item.valueKind()
            if not index
            {
                itemKind      = kind
                itemKindState = 1
            }
            else if kind != itemKind
            {
                itemKindState = 0xFF
            }

            result.appendDecodedArrayItem(#move item)
        }

        if unreadBytes(ref input)
        {
            fail SerializationError{"TagBin array payload has trailing bytes"}
        }

        result.setDecodedArrayItemKind(itemKind, itemKindState)
        result.markLegacyArrayEncoding()
        return result
    }

    private func decodeMap(state: *DecodeState, depth: u64, payload: [..] const u8)->Value fail
    {
        var input = ByteStream.openRead(payload)
        let count = try readStreamVarint(ref input)
        if count > MaxItems or count > unreadBytes(ref input) / 4
        {
            fail SerializationError{"TagBin map count or framing is invalid"}
        }

        var result = Value.map()
        try chargeDecodedElements(state, count, #sizeof(ValueMapEntry))
        try result.reserveMapEntries(count)
        var previousKey: [..] const u8 = []
        for index in count
        {
            let keyStart = input.position()
            var key      = try decodeValue(ref input, state, depth + 1)
            let keyBytes = payload[keyStart until input.position()]
            if index and compareBytes(previousKey, keyBytes) >= 0
            {
                fail SerializationError{"TagBin map keys are duplicate or unsorted"}
            }

            previousKey = keyBytes
            var item = try decodeValue(ref input, state, depth + 1)
            try result.addEntryMove(#move key, #move item)
        }

        if unreadBytes(ref input)
        {
            fail SerializationError{"TagBin map payload has trailing bytes"}
        }

        return result
    }

    // Reads the type ID and the schema version that start a record or extension payload. The input
    // holds the whole type ID.
    private func readSchemaId(input: *ByteStream)->{ typeId: Guid128, version: u32 } fail
    {
        let typeId = readTypeId(input.remainingBytes())
        input.advance(#sizeof(Guid128))
        let version = try readStreamVarint(input)
        if version > Swag.U32.Max
        {
            fail SerializationError{"TagBin schema version exceeds u32"}
        }

        return {typeId, cast(u32, version)}
    }

    private func decodeValue(stream: *ByteStream, state: *DecodeState, depth: u64)->Value fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        state.nodes += 1
        if state.nodes > state.maxNodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        let kind   = stream.readU8()
        let length = try readStreamVarint(stream)
        if length > MaxValueBytes or length > unreadBytes(stream)
        {
            fail SerializationError{"TagBin value length is invalid"}
        }

        let payload = stream.remainingBytes()[until length]
        stream.advance(length)
        switch kind
        {
        case 0:
            if length
            {
                fail SerializationError{"TagBin null payload must be empty"}
            }

            return Value.nullValue()

        case 1, 2:
            if length
            {
                fail SerializationError{"TagBin boolean payload must be empty"}
            }

            return Value.fromBool(kind == 2)

        case 3, 4:
            var cursor: u64
            let encoded = try readVarint(payload, ref cursor)
            if cursor != length
            {
                fail SerializationError{"TagBin integer payload has trailing bytes"}
            }

            return kind == 3 ? Value.fromS64(unzigzag(encoded)) : Value.fromU64(encoded)

        case 5:
            if length != 4
            {
                fail SerializationError{"TagBin binary32 payload must contain four bytes"}
            }

            var input = ByteStream.openRead(payload)
            return Value.fromF32(cast #bit (f32, try input.readLittleEndian!{u32}()))

        case 6:
            if length != 8
            {
                fail SerializationError{"TagBin binary64 payload must contain eight bytes"}
            }

            var input = ByteStream.openRead(payload)
            return Value.fromF64(cast #bit (f64, try input.readLittleEndian!{u64}()))

        case 7:
            if length > MaxStringBytes or not fastIsValidText(payload)
            {
                fail SerializationError{"TagBin text is invalid or exceeds the string limit"}
            }

            try chargeDecodedAllocation(state, length)
            return Value.fromValidatedText(cast(string, payload))

        case 8:
            try chargeDecodedAllocation(state, length)
            return Value.fromBytes(payload)

        case 9:
            return try decodeSequence(state, depth, payload)

        case 10:
            return try decodeMap(state, depth, payload)

        case 11:
            if length < #sizeof(Guid128)
            {
                fail SerializationError{"TagBin nested record header is truncated"}
            }

            var input  = ByteStream.openRead(payload)
            let schema = try readSchemaId(ref input)
            var result = try decodeRecordBody(ref input, state, depth, schema.typeId, schema.version)
            if unreadBytes(ref input)
            {
                fail SerializationError{"TagBin nested record payload contains trailing bytes"}
            }

            return result

        case 12:
            if length < #sizeof(Guid128)
            {
                fail SerializationError{"TagBin extension header is truncated"}
            }

            var input  = ByteStream.openRead(payload)
            let schema = try readSchemaId(ref input)
            let bytes  = input.remainingBytes()
            try chargeDecodedAllocation(state, bytes.count)
            return try Value.extension(schema.typeId, schema.version, bytes)

        case PackedArrayKind:
            return try decodePackedArray(state, depth, payload)

        default:
            try chargeDecodedAllocation(state, length)
            return try Value.opaque(kind, payload)
        }
    }

    // Decodes one self-delimiting value node. Typed readers use this only to validate or retain
    // fields unknown to their schema; known values use direct cursor reads into the destination.
    internal func decodeValueBytes(bytes: [..] const u8,
                                   maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        var nodeCount: u64
        return try decodeValueBytesWithBudget(bytes, ref nodeCount, 0, maxDecodedAllocationBytes: maxDecodedAllocationBytes)
    }

    // Validates an unknown value while sharing the document node budget with the direct reader.
    internal func decodeValueBytesWithBudget(bytes: [..] const u8, nodeCount: *u64, depth: u64, maxNodes: u64 = MaxNodes, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        var allocationBytes: u64
        return try decodeValueBytesWithSharedBudget(bytes, nodeCount, ref allocationBytes, depth, maxNodes, maxDecodedAllocationBytes)
    }

    // Direct readers pass a document-wide allocation ledger so unknown fields add
    // to allocations already made while decoding known fields.
    internal func decodeValueBytesWithSharedBudget(bytes: [..] const u8, nodeCount: *u64, allocationBytes: *u64, depth: u64, maxNodes: u64 = MaxNodes, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        if not bytes.count or bytes.count > MaxValueBytes
        {
            fail SerializationError{"TagBin value length is invalid"}
        }

        var stream = ByteStream.openRead(bytes)
        var state: DecodeState = {nodes: deref nodeCount,
                                  maxNodes: maxNodes,
                                  allocationBytes: deref allocationBytes,
                                  maxAllocationBytes: maxDecodedAllocationBytes}
        let value = try decodeValue(ref stream, ref state, depth)
        deref nodeCount       = state.nodes
        deref allocationBytes = state.allocationBytes
        if unreadBytes(ref stream)
        {
            fail SerializationError{"TagBin value contains trailing bytes"}
        }

        return value
    }

    // Encodes a single value node for preservation of typed-reader unknown fields.
    internal func encodeValueBytes(value: *const Value)->Array!{u8}
    {
        var nodeCount: u64
        return encodeValueBytesWithBudget(value, ref nodeCount, 0)
    }

    // Encodes a retained unknown value while sharing the document node budget with the direct writer.
    internal func encodeValueBytesWithBudget(value: *const Value, nodeCount: *u64, depth: u64, maxNodes: u64 = MaxNodes)->Array!{u8}
    {
        var result: Array!{u8}
        var state = EncodeState{nodes: deref nodeCount, maxNodes: maxNodes}
        catch writeValue(ref result, value, ref state, depth) { result.clear() }
        deref nodeCount = state.nodes
        return result
    }

    // Encodes a root record as a canonical TagBin document.
    //
    // The returned [[Core.Array]] owns the complete document. Records use ascending stable
    // field IDs, maps use encoded-key byte order, and all varints use shortest form. Numeric
    // payloads use little-endian bytes. Inputs exceeding the format limits fail with
    // [[Core.Errors.SerializationError]].
    public func encode(root: *const Value)->Array!{u8} fail
    {
        if root.valueKind() != .Record
        {
            fail SerializationError{"TagBin root must be a record"}
        }

        var state:  EncodeState
        var result: #returntype
        beginDocument(ref result, try root.getTypeId(), try root.getSchemaVersion())
        try writeRecordBody(ref result, root, ref state, 0)
        if result.count > MaxDocumentBytes
        {
            fail SerializationError{"TagBin document exceeds the document limit"}
        }

        finishDocument(ref result)
        return result
    }

    // Decodes one complete TagBin document into a generic typed record value.
    //
    // The input slice is borrowed only for this call. Decoding validates the envelope, CRC-32C,
    // UTF-8, canonical varints, sorted unique record fields and map keys, and resource limits.
    // Unsupported versions, malformed or truncated input, and limit violations fail with
    // [[Core.Errors.SerializationError]]. Untouched fields re-encode byte-for-byte; floating-point
    // values keep their original bit patterns and unknown kinds/extensions keep their payloads.
    public func decode(bytes: [..] const u8)->Value fail
    {
        let header = try readDocumentHeader(bytes)
        var stream = ByteStream.openRead(bytes[HeaderSize to])
        var state: DecodeState
        let result = try decodeRecordBody(ref stream, ref state, 0, header.typeId, header.version)
        if unreadBytes(ref stream)
        {
            fail SerializationError{"TagBin root payload contains trailing bytes"}
        }

        return result
    }
}
