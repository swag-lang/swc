#global public
#global namespace Serialization

using Core.Errors

// Encodes and decodes TagBin v2 documents and their generic values.
//
// TagBin v2 uses stable nonzero UUID type IDs, stable field IDs, length-delimited values,
// canonical varints, UTF-8 text, and CRC-32C document checksums. The memory API validates
// complete documents and preserves untouched value wire bytes when they are relayed. TagBin v1
// remains available unchanged for existing documents.
namespace TagBin2
{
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
        maxNodes:           u64
        allocationBytes:    u64
        maxAllocationBytes: u64
    }

    private struct EncodeState
    {
        nodes:    u64
        maxNodes: u64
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
            fail SerializationError{"TagBin v2 decoded allocation budget exceeded"}
        }

        let charge = requestedBytes * 2 + AllocationOverheadBytes
        if deref allocationBytes > maxAllocationBytes or
           charge > maxAllocationBytes - deref allocationBytes
        {
            fail SerializationError{"TagBin v2 decoded allocation budget exceeded"}
        }

        deref allocationBytes += charge
    }

    private func chargeDecodedElements(state: *DecodeState, count, elementSize: u64) fail
    {
        if elementSize and count > Swag.U64.Max / elementSize
        {
            fail SerializationError{"TagBin v2 decoded allocation budget exceeded"}
        }

        try chargeDecodedAllocation(state, count * elementSize)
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

    private struct TextKeyRef
    {
        bytes: [..] const u8
        index: u64
    }

    private func compareBytes(left: [..] const u8, right: [..] const u8)->s32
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

    // Compares the canonical wire bytes of two varints without materializing them.
    private func compareEncodedVarints(left, right: u64)->s32
    {
        var leftValue  = left
        var rightValue = right
        while true
        {
            let leftMore  = leftValue >= 0x80
            let rightMore = rightValue >= 0x80
            let leftByte  = cast(u8, (leftValue & 0x7F) | (leftMore ? 0x80 : 0))
            let rightByte = cast(u8, (rightValue & 0x7F) | (rightMore ? 0x80 : 0))
            if leftByte < rightByte
            {
                return -1
            }

            if leftByte > rightByte
            {
                return 1
            }

            if not leftMore and not rightMore
            {
                return 0
            }

            leftValue  >>= 7
            rightValue >>= 7
        }
    }

    // Text key wire nodes all start with kind 7; compare their encoded length varint
    // and UTF-8 bytes directly, matching compareBytes over the complete node.
    private func compareTextKeyRefs(left, right: TextKeyRef)->s32
    {
        let lengthOrder = compareEncodedVarints(left.bytes.count, right.bytes.count)
        if lengthOrder != 0
        {
            return lengthOrder
        }

        return compareBytes(left.bytes, right.bytes)
    }

    private func appendVarint(destination: *Array!{u8}, value: u64)
    {
        // One growth check for the whole varint instead of one per byte.
        if value < 0x80
        {
            destination.emplaceAddress()[0] = cast(u8, value)
            return
        }

        let output  = destination.emplaceAddress(cast(u32, varintWidth(value)))
        var current = value
        var index   = 0_u64
        while current >= 0x80
        {
            output[index] = cast(u8, (current & 0x7F) | 0x80)
            current >>= 7
            index   += 1
        }

        output[index] = cast(u8, current)
    }

    #[Swag.Inline]
    private func varintWidth(value: u64)->u64
    {
        // Seven payload bits per byte; zero still needs one byte.
        let bits = 64 - Math.leadingZeros(value | 1)
        return (bits + 6) / 7
    }

    #[Swag.Inline]
    private func ensureOutputCapacity(output: *Array!{u8}, additional: u64) fail
    {
        if additional > MaxDocumentBytes + TemporaryPrefixBytes or
           output.count > MaxDocumentBytes + TemporaryPrefixBytes - additional
        {
            fail SerializationError{"TagBin v2 document exceeds the document limit"}
        }
    }

    #[Swag.Inline]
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

    private func packedArraySubtype(value: *const Value)->u8 fail
    {
        if not value.count()
        {
            return PackedUnsupported
        }

        let items = try value.arrayItems()
        let first = items[0].valueKind()
        var subtype: u8
        switch first
        {
        case .Boolean:  subtype = PackedBool
        case .Signed:   subtype = PackedSigned
        case .Unsigned: subtype = PackedUnsigned
        case .Float32:  subtype = PackedFloat32
        case .Float64:  subtype = PackedFloat64
        case .Text:     subtype = PackedText
        default:        return PackedUnsupported
        }

        for index in items.count
        {
            if items[index].valueKind() != first
            {
                return PackedUnsupported
            }
        }

        return subtype
    }

    private func writePackedArrayPayload(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth, payloadStart: u64, subtype: u8) fail
    {
        let count = value.count()
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin v2 packed array count is invalid"}
        }

        if depth + 1 > MaxDepth
        {
            fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
        }

        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit or count > nodeLimit - state.nodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        state.nodes += count

        try appendValueBytes(output, payloadStart, [subtype])
        try appendPayloadVarint(output, payloadStart, count)
        // `packedArraySubtype` checked that every item has the subtype's kind, so the loops below
        // read the payload fields directly.
        let items = try value.arrayItems()
        switch subtype
        {
        case PackedBool:
            var packed = 0_u8
            var index  = 0_u64
            while index < count
            {
                if items[index].booleanValue
                {
                    packed |= cast(u8, 1_u32 << cast(u32, index % 8))
                }

                if index % 8 == 7 or index + 1 == count
                {
                    try ensureOutputCapacity(output, 1)
                    try ensurePayloadCapacity(output, payloadStart, 1)
                    output.add(packed)
                    packed = 0
                }

                index += 1
            }

        case PackedSigned:
            for index in items.count
            {
                let signed = items[index].signedValue
                var zigzag: u64
                if signed >= 0
                {
                    zigzag = cast(u64, signed) * 2
                }
                else
                {
                    zigzag = cast(u64, -(signed + 1)) * 2 + 1
                }

                try appendPayloadVarint(output, payloadStart, zigzag)
            }

        case PackedUnsigned:
            for index in items.count
            {
                try appendPayloadVarint(output, payloadStart, items[index].unsignedValue)
            }

        case PackedFloat32:
            for index in items.count
            {
                let item = ref items[index]
                if item.hasPreservedWire()
                {
                    let wire = item.preservedWireBytes()
                    if wire.count != 6 or wire[0] != 5 or wire[1] != 4
                    {
                        fail SerializationError{"TagBin v2 preserved binary32 wire is invalid"}
                    }

                    try appendValueBytes(output, payloadStart, wire[2 to])
                }
                else
                {
                    let bits = cast #bit (u32, item.float32Value)
                    try ensureOutputCapacity(output, 4)
                    try ensurePayloadCapacity(output, payloadStart, 4)
                    var stream = ByteStream.openWrite(output)
                    stream.setPosition(output.count)
                    stream.writeLittleEndian(bits)
                }
            }

        case PackedFloat64:
            for index in items.count
            {
                let item = ref items[index]
                if item.hasPreservedWire()
                {
                    let wire = item.preservedWireBytes()
                    if wire.count != 10 or wire[0] != 6 or wire[1] != 8
                    {
                        fail SerializationError{"TagBin v2 preserved binary64 wire is invalid"}
                    }

                    try appendValueBytes(output, payloadStart, wire[2 to])
                }
                else
                {
                    let bits = cast #bit (u64, item.float64Value)
                    try ensureOutputCapacity(output, 8)
                    try ensurePayloadCapacity(output, payloadStart, 8)
                    var stream = ByteStream.openWrite(output)
                    stream.setPosition(output.count)
                    stream.writeLittleEndian(bits)
                }
            }

        case PackedText:
            for index in items.count
            {
                let bytes = try items[index].textBytes()
                if bytes.count > MaxStringBytes or not Utf8.isValid(bytes)
                {
                    fail SerializationError{"TagBin v2 packed text is invalid or exceeds the string limit"}
                }

                try appendPayloadVarint(output, payloadStart, bytes.count)
                try appendValueBytes(output, payloadStart, bytes)
            }

        default:
            fail SerializationError{"TagBin v2 packed array subtype is unsupported"}
        }

        try ensurePayloadCapacity(output, payloadStart, 0)
    }

    private func reserveVarint(output: *Array!{u8}) fail
    {
        // Backpatch reservations are transient and bounded by the maximum nesting depth.
        if output.count > MaxDocumentBytes + TemporaryPrefixBytes - 10
        {
            fail SerializationError{"TagBin v2 document exceeds the document limit"}
        }

        Memory.clear(output.emplaceAddress(10), 10)
    }

    private func backpatchVarint(output: *Array!{u8}, offset: u64, payloadStart: u64, value: u64)
    {
        var prefix: [10]u8
        var width     = 0_u64
        var remaining = value
        while remaining >= 0x80
        {
            prefix[width] = cast(u8, (remaining & 0x7F) | 0x80)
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

        Memory.copy(output.storage() + offset, ref prefix, width)
    }

    private func readVarint(source: *ByteStream)->u64 fail
    {
        var value = 0_u64
        var index = 0_u32
        while index < 10
        {
            if source.position() >= source.length()
            {
                fail SerializationError{"TagBin v2 varint is truncated"}
            }

            let byte = source.readU8()
            if index == 9 and byte > 1
            {
                fail SerializationError{"TagBin v2 varint exceeds u64"}
            }

            value |= cast(u64, byte & 0x7F) << (index * 7)
            if byte < 0x80
            {
                if index > 0 and byte == 0
                {
                    fail SerializationError{"TagBin v2 contains a noncanonical varint"}
                }

                return value
            }

            index += 1
        }

        fail SerializationError{"TagBin v2 varint is too long"}
    }

    // Keeps the wire bytes of a decoded node that a re-encode must reproduce exactly. The node is
    // updated in place: passing a `Value` by value would copy its whole subtree.
    private func preserveNode(value: *Value, kind: u8, payload: [..] const u8, state: *DecodeState) fail
    {
        var shouldPreserve = kind == 5 or kind == 6
        if kind == 9 and try packedArraySubtype(value) != PackedUnsupported
        {
            shouldPreserve = true
        }

        if not shouldPreserve
        {
            return
        }

        // The retained wire node duplicates the input slice into owned storage.
        try chargeDecodedAllocation(state, 1 + varintWidth(payload.count) + payload.count)
        var wire: Array!{u8}
        wire.add(kind)
        appendVarint(ref wire, payload.count)
        wire.add(payload)
        value.setPreservedWire(wire.toSlice())
    }

    private func writeRecordBody(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth: u64, enclosingPayloadStart: u64 = Swag.U64.Max) fail
    {
        if value.count() > MaxItems
        {
            fail SerializationError{"TagBin v2 record exceeds the item limit"}
        }

        let fields     = try value.recordFields()
        var isSorted   = true
        var previousId = 0_u32
        for index in fields.count
        {
            if not fields[index].id
            {
                fail SerializationError{"TagBin v2 record field ID cannot be zero"}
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
                fail SerializationError{"TagBin v2 record field IDs must be unique"}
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

    private func writeValue(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth: u64) fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
        }

        state.nodes += 1
        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        if value.hasPreservedWire()
        {
            if value.valueKind() == .Array
            {
                let count = value.count()
                if count > MaxItems or depth + 1 > MaxDepth
                {
                    fail SerializationError{"TagBin v2 preserved array exceeds item or depth limits"}
                }

                let preservedNodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
                if state.nodes > preservedNodeLimit or count > preservedNodeLimit - state.nodes
                {
                    fail SerializationError{"TagBin v2 node count exceeds the limit"}
                }

                state.nodes += count
            }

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
            kind = value.booleanValue ? 2 : 1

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
            output.add(cast([..] const u8, ""))

        case .Signed:
            let signed = value.signedValue
            var zigzag: u64
            if signed >= 0
            {
                zigzag = cast(u64, signed) * 2
            }
            else
            {
                zigzag = cast(u64, -(signed + 1)) * 2 + 1
            }

            try appendBoundedVarint(output, zigzag)

        case .Unsigned:
            try appendBoundedVarint(output, value.unsignedValue)

        case .Float32:
            let bits = cast #bit (u32, value.float32Value)
            try ensureOutputCapacity(output, 4)
            try ensurePayloadCapacity(output, payloadStart, 4)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(bits)

        case .Float64:
            let bits = cast #bit (u64, value.float64Value)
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

            if kind == PackedArrayKind
            {
                try writePackedArrayPayload(output, value, state, depth, payloadStart, try packedArraySubtype(value))
            }
            else
            {
                try appendBoundedVarint(output, value.count())
                try ensurePayloadCapacity(output, payloadStart, 0)
                let items = try value.arrayItems()
                for index in items.count
                {
                    try writeValue(output, ref items[index], state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                }
            }

        case .Map:
            if value.count() > MaxItems
            {
                fail SerializationError{"TagBin v2 map exceeds the item limit"}
            }

            let mapEntries = try value.mapEntries()
            var textOnly   = true
            for index in mapEntries.count
            {
                if mapEntries[index].key.valueKind() != .Text
                {
                    textOnly = false
                    break
                }
            }

            if textOnly
            {
                var order: Array!{TextKeyRef}
                for index in mapEntries.count
                {
                    order.add({bytes: expect mapEntries[index].key.textBytes(), index: index})
                }

                order.sort(func||(left, right: TextKeyRef)->s32 => compareTextKeyRefs(left, right))
                try appendBoundedVarint(output, mapEntries.count)
                var hasPrevious = false
                var previousKey: TextKeyRef = {bytes: cast([..] const u8, ""), index: 0_u64}
                for index in order.count
                {
                    let keyRef = order[index]
                    if hasPrevious and compareTextKeyRefs(previousKey, keyRef) == 0
                    {
                        fail SerializationError{"TagBin v2 map contains duplicate encoded keys"}
                    }

                    try writeValue(output, ref mapEntries[keyRef.index].key, state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                    try writeValue(output, ref mapEntries[keyRef.index].value, state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                    previousKey = keyRef
                    hasPrevious = true
                }
            }
            else
            {
                var entries: Array!{EncodedMapEntry}
                var order:   Array!{u64}
                var encodedKeyBytes = 0_u64
                for index in mapEntries.count
                {
                    let entry = ref mapEntries[index]
                    var key: Array!{u8}
                    try writeValue(ref key, ref entry.key, state, depth + 1)
                    if key.count > MaxDocumentBytes - encodedKeyBytes
                    {
                        fail SerializationError{"TagBin v2 encoded map keys exceed the document limit"}
                    }

                    encodedKeyBytes += key.count
                    entries.add(EncodedMapEntry{key: #move key, index: index})
                    order.add(index)
                }

                order.sort(func|entries = ref entries|(left, right: u64)->s32 => compareBytes(entries[left].key.toSlice(), entries[right].key.toSlice()))
                try appendBoundedVarint(output, value.count())
                var previousIndex = 0_u64
                var hasPrevious   = false
                for index in order.count
                {
                    let entry = ref entries[order[index]]
                    if hasPrevious and compareBytes(entries[previousIndex].key.toSlice(), entry.key.toSlice()) == 0
                    {
                        fail SerializationError{"TagBin v2 map contains duplicate encoded keys"}
                    }

                    try appendValueBytes(output, payloadStart, entry.key.toSlice())
                    previousIndex = order[index]
                    hasPrevious   = true
                    let mapEntry = ref mapEntries[entry.index]
                    try writeValue(output, ref mapEntry.value, state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                }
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
            let payload = try value.opaquePayload().toSlice()
            if kind == PackedArrayKind
            {
                var packedInput = ByteStream.openRead(payload)
                if packedInput.length() < 2
                {
                    fail SerializationError{"TagBin v2 opaque packed array header is truncated"}
                }

                let subtype = packedInput.readU8()
                if subtype <= PackedText
                {
                    fail SerializationError{"TagBin v2 opaque packed subtype is assigned"}
                }

                let count = try readVarint(ref packedInput)
                if not count or count > MaxItems
                {
                    fail SerializationError{"TagBin v2 opaque packed array count is invalid"}
                }

                if depth + 1 > MaxDepth
                {
                    fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
                }

                if state.nodes > nodeLimit or count > nodeLimit - state.nodes
                {
                    fail SerializationError{"TagBin v2 node count exceeds the limit"}
                }

                state.nodes += count
            }

            try appendValueBytes(output, payloadStart, payload)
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

        try chargeDecodedElements(state, count, #sizeof(ValueField))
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
            var field       = try decodeValue(ref fieldStream, state, depth + 1)
            if fieldStream.position() != fieldStream.length()
            {
                fail SerializationError{"TagBin v2 field contains trailing value bytes"}
            }

            try result.appendSortedFieldMove(cast(u32, id), #move field)
            index += 1
        }

        return result
    }

    private func decodePackedArray(input: *ByteStream, state: *DecodeState, depth: u64, payload: [..] const u8)->Value fail
    {
        if not input.length()
        {
            fail SerializationError{"TagBin v2 packed array header is truncated"}
        }

        let subtype = input.readU8()
        let count   = try readVarint(input)
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin v2 packed array count is invalid"}
        }

        if depth + 1 > MaxDepth
        {
            fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
        }

        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit or count > nodeLimit - state.nodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        state.nodes += count

        if subtype > PackedText
        {
            // Validate the shared header and budgets, then retain future item payloads opaquely.
            try chargeDecodedAllocation(state, payload.count)
            return try Value.opaque(PackedArrayKind, payload)
        }

        try chargeDecodedElements(state, count, #sizeof(Value))
        var result = Value.array()
        try result.reserveArrayItems(count)
        switch subtype
        {
        case PackedBool:
            let byteCount = count / 8 + (count % 8 ? 1 : 0)
            if byteCount != input.length() - input.position()
            {
                fail SerializationError{"TagBin v2 packed boolean array length is invalid"}
            }

            let dataStart = input.position()
            if count % 8
            {
                let lastByte  = payload[dataStart + byteCount - 1]
                let validBits = cast(u8, (1_u32 << cast(u32, count % 8)) - 1)
                if lastByte & (0xFF_u8 ^ validBits)
                {
                    fail SerializationError{"TagBin v2 packed boolean array has nonzero padding bits"}
                }
            }

            var index = 0_u64
            while index < count
            {
                let byte = payload[dataStart + index / 8]
                let mask = cast(u8, 1_u32 << cast(u32, index % 8))
                result.appendBoolItem((byte & mask) != 0)
                index += 1
            }

            input.advance(byteCount)

        case PackedSigned:
            var index = 0_u64
            while index < count
            {
                let encoded = try readVarint(input)
                let decoded = cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
                result.appendSignedItem(decoded)
                index += 1
            }

        case PackedUnsigned:
            var index = 0_u64
            while index < count
            {
                result.appendUnsignedItem(try readVarint(input))
                index += 1
            }

        case PackedFloat32:
            if count > (input.length() - input.position()) / 4 or
               count * 4 != input.length() - input.position()
            {
                fail SerializationError{"TagBin v2 packed binary32 array length is invalid"}
            }

            var index = 0_u64
            while index < count
            {
                let start = input.position()
                let bits  = try input.readLittleEndian!{u32}()
                var item  = Value.fromF32(cast #bit (f32, bits))
                try preserveNode(ref item, 5, payload[start until start + 4], state)
                try result.appendMove(#move item)
                index += 1
            }

        case PackedFloat64:
            if count > (input.length() - input.position()) / 8 or
               count * 8 != input.length() - input.position()
            {
                fail SerializationError{"TagBin v2 packed binary64 array length is invalid"}
            }

            var index = 0_u64
            while index < count
            {
                let start = input.position()
                let bits  = try input.readLittleEndian!{u64}()
                var item  = Value.fromF64(cast #bit (f64, bits))
                try preserveNode(ref item, 6, payload[start until start + 8], state)
                try result.appendMove(#move item)
                index += 1
            }

        case PackedText:
            var index = 0_u64
            while index < count
            {
                let stringLength = try readVarint(input)
                if stringLength > MaxStringBytes or stringLength > input.length() - input.position()
                {
                    fail SerializationError{"TagBin v2 packed text length is invalid"}
                }

                let bytes = input.remainingBytes()[until stringLength]
                if not Utf8.isValid(bytes)
                {
                    fail SerializationError{"TagBin v2 packed text is invalid UTF-8"}
                }

                try chargeDecodedAllocation(state, stringLength)
                try result.appendMove(try Value.fromText(cast(string, bytes)))
                input.advance(stringLength)
                index += 1
            }

        default:
            fail SerializationError{"TagBin v2 packed array subtype is unsupported"}
        }

        if input.position() != input.length()
        {
            fail SerializationError{"TagBin v2 packed array payload contains trailing bytes"}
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
        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit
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

            var node = Value.nullValue()
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 1, 2:
            if length
            {
                fail SerializationError{"TagBin v2 boolean payload must be empty"}
            }

            var node = Value.fromBool(kind == 2)
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 3:
            let encoded = try readVarint(ref input)
            if input.position() != length
            {
                fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
            }

            let decoded = cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
            var node = Value.fromS64(decoded)
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 4:
            let decoded = try readVarint(ref input)
            if input.position() != length
            {
                fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
            }

            var node = Value.fromU64(decoded)
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 5:
            if length != 4
            {
                fail SerializationError{"TagBin v2 binary32 payload must contain four bytes"}
            }

            let bits = try input.readLittleEndian!{u32}()
            var node = Value.fromF32(cast #bit (f32, bits))
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 6:
            if length != 8
            {
                fail SerializationError{"TagBin v2 binary64 payload must contain eight bytes"}
            }

            let bits = try input.readLittleEndian!{u64}()
            var node = Value.fromF64(cast #bit (f64, bits))
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 7:
            if length > MaxStringBytes or not Utf8.isValid(payload)
            {
                fail SerializationError{"TagBin v2 text is invalid or exceeds the string limit"}
            }

            try chargeDecodedAllocation(state, length)
            var node = try Value.fromText(cast(string, payload))
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 8:
            try chargeDecodedAllocation(state, length)
            var node = Value.fromBytes(payload)
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case 9:
            let count = try readVarint(ref input)
            if count > MaxItems or count > (input.length() - input.position()) / 2
            {
                fail SerializationError{"TagBin v2 array count or framing is invalid"}
            }

            var result = Value.array()
            try chargeDecodedElements(state, count, #sizeof(Value))
            try result.reserveArrayItems(count)
            var index = 0_u64
            while index < count
            {
                var item = try decodeValue(ref input, state, depth + 1)
                try result.appendMove(#move item)
                index += 1
            }

            if input.position() != length
            {
                fail SerializationError{"TagBin v2 array payload has trailing bytes"}
            }

            try preserveNode(ref result, kind, payload, state)
            return #move result

        case 10:
            let count = try readVarint(ref input)
            if count > MaxItems or count > (input.length() - input.position()) / 4
            {
                fail SerializationError{"TagBin v2 map count or framing is invalid"}
            }

            var result = Value.map()
            try chargeDecodedElements(state, count, #sizeof(ValueMapEntry))
            try result.reserveMapEntries(count)
            var previousKeyStart  = 0_u64
            var previousKeyLength = 0_u64
            var hasPreviousKey    = false
            var index = 0_u64
            while index < count
            {
                let keyStart  = input.position()
                var key       = try decodeValue(ref input, state, depth + 1)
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
                var item = try decodeValue(ref input, state, depth + 1)
                try result.addEntryMove(#move key, #move item)
                index += 1
            }

            if input.position() != length
            {
                fail SerializationError{"TagBin v2 map payload has trailing bytes"}
            }

            try preserveNode(ref result, kind, payload, state)
            return #move result

        case 11:
            if length < 16
            {
                fail SerializationError{"TagBin v2 nested record header is truncated"}
            }

            var typeId: Guid128
            Memory.copy(ref typeId.bytes, payload.buffer, 16)
            input.advance(16)
            let version = try readVarint(ref input)
            if version > Swag.U32.Max
            {
                fail SerializationError{"TagBin v2 schema version exceeds u32"}
            }

            var result = try decodeRecordBody(ref input, state, depth, typeId, cast(u32, version))
            if input.position() != length
            {
                fail SerializationError{"TagBin v2 nested record payload contains trailing bytes"}
            }

            try preserveNode(ref result, kind, payload, state)
            return #move result

        case 12:
            if length < 16
            {
                fail SerializationError{"TagBin v2 extension header is truncated"}
            }

            var typeId: Guid128
            Memory.copy(ref typeId.bytes, payload.buffer, 16)
            input.advance(16)
            let version = try readVarint(ref input)
            if version > Swag.U32.Max
            {
                fail SerializationError{"TagBin v2 schema version exceeds u32"}
            }

            let extensionBytes = input.remainingBytes()
            try chargeDecodedAllocation(state, extensionBytes.count)
            var node = try Value.extension(typeId, cast(u32, version), extensionBytes)
            try preserveNode(ref node, kind, payload, state)
            return #move node

        case PackedArrayKind:
            return try decodePackedArray(ref input, state, depth, payload)

        default:
            try chargeDecodedAllocation(state, length)
            var node = try Value.opaque(kind, payload)
            try preserveNode(ref node, kind, payload, state)
            return #move node
        }
    }

    // Decodes one self-delimiting value node. Typed readers use this only to validate or retain
    // fields unknown to their schema; known values use direct cursor reads into the destination.
    internal func decodeValueBytes(bytes: [..] const u8, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        if not bytes.count or bytes.count > MaxValueBytes
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        var stream = ByteStream.openRead(bytes)
        var state: DecodeState
        state.maxNodes = MaxNodes
        state.maxAllocationBytes = maxDecodedAllocationBytes
        let value = try decodeValue(ref stream, ref state, 0)
        if stream.position() != stream.length()
        {
            fail SerializationError{"TagBin v2 value contains trailing bytes"}
        }

        return value
    }

    // Validates an unknown value while sharing the document node budget with the direct reader.
    internal func decodeValueBytesWithBudget(bytes: [..] const u8, nodeCount: *u64, depth: u64, maxNodes: u64 = MaxNodes, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        if not bytes.count or bytes.count > MaxValueBytes
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        var stream = ByteStream.openRead(bytes)
        var state: DecodeState
        state.nodes    = deref nodeCount
        state.maxNodes = maxNodes
        state.maxAllocationBytes = maxDecodedAllocationBytes
        let value = try decodeValue(ref stream, ref state, depth)
        deref nodeCount = state.nodes
        if stream.position() != stream.length()
        {
            fail SerializationError{"TagBin v2 value contains trailing bytes"}
        }

        return value
    }

    // Direct readers pass a document-wide allocation ledger so unknown fields add
    // to allocations already made while decoding known fields.
    internal func decodeValueBytesWithSharedBudget(bytes: [..] const u8, nodeCount: *u64, allocationBytes: *u64, depth: u64, maxNodes: u64 = MaxNodes, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        if not bytes.count or bytes.count > MaxValueBytes
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        var stream = ByteStream.openRead(bytes)
        var state: DecodeState
        state.nodes              = deref nodeCount
        state.maxNodes           = maxNodes
        state.allocationBytes    = deref allocationBytes
        state.maxAllocationBytes = maxDecodedAllocationBytes
        let value = try decodeValue(ref stream, ref state, depth)
        deref nodeCount       = state.nodes
        deref allocationBytes = state.allocationBytes
        if stream.position() != stream.length()
        {
            fail SerializationError{"TagBin v2 value contains trailing bytes"}
        }

        return value
    }

    // Encodes a single value node for preservation of typed-reader unknown fields.
    internal func encodeValueBytes(value: *const Value)->Array!{u8}
    {
        var result:  Array!{u8}
        var state:   EncodeState
        var outcome: Swag.Error
        catch writeValue(ref result, value, ref state, 0) into outcome
        if outcome.value() != null
        {
            result.clear()
        }

        return result
    }

    // Encodes a retained unknown value while sharing the document node budget with the direct writer.
    internal func encodeValueBytesWithBudget(value: *const Value, nodeCount: *u64, depth: u64, maxNodes: u64 = MaxNodes)->Array!{u8}
    {
        var result: Array!{u8}
        var state:  EncodeState
        state.nodes    = deref nodeCount
        state.maxNodes = maxNodes
        var outcome: Swag.Error
        catch writeValue(ref result, value, ref state, depth) into outcome
        deref nodeCount = state.nodes
        if outcome.value() != null
        {
            result.clear()
        }

        return result
    }

    // Encodes a root record as a canonical TagBin v2 document.
    //
    // The returned [[Core.Array]] owns the complete document. Records use ascending stable
    // field IDs, maps use encoded-key byte order, and all varints use shortest form. Numeric
    // payloads use little-endian bytes. Inputs exceeding the format limits fail with
    // [[Core.Errors.SerializationError]].
    public func encode(root: *const Value)->Array!{u8} fail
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
        var header = ByteStream.openWrite(ref result)
        header.setPosition(result.count)
        header.writeLittleEndian(2_u16)
        header.writeLittleEndian(0_u16)
        header.writeLittleEndian(0_u32)
        result.add(typeId.bytes)
        header = ByteStream.openWrite(ref result)
        header.setPosition(result.count)
        header.writeLittleEndian(version)
        header.writeLittleEndian(0_u64)
        header.writeLittleEndian(0_u32)
        let payloadStart = result.count
        try writeRecordBody(ref result, root, ref state, 0)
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
    public func decode(bytes: [..] const u8)->Value fail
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

        // Major-2 minor versions are additive-only and retain this core framing grammar.
        // Unknown header flags remain reserved and invalid for major 2.
        discard minor
        if major != 2 or flags
        {
            fail SerializationError{"TagBin v2 version or flags are unsupported"}
        }

        var typeId: Guid128
        Memory.copy(ref typeId.bytes, bytes.buffer + 16, 16)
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
        state.maxNodes = MaxNodes
        state.maxAllocationBytes = MaxDecodedAllocationBytes
        let result = try decodeRecordBody(ref payloadStream, ref state, 0, typeId, version)
        if payloadStream.position() != payloadStream.length()
        {
            fail SerializationError{"TagBin v2 root payload contains trailing bytes"}
        }

        return result
    }
}
