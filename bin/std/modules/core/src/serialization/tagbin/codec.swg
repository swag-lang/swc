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

    private struct EncodedMapEntry
    {
        start:  u64
        length: u64
        index:  u64
    }

    private struct TextKeyRef
    {
        bytes: [..] const u8
        index: u64
    }

    private func compareBytes(left: [..] const u8, right: [..] const u8)->s32
    {
        let common = Math.min(left.count, right.count)
        if common
        {
            let order = Memory.compare(left.buffer, right.buffer, common)
            if order != 0
            {
                return order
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

        if not left.bytes.count
        {
            return 0
        }

        return Memory.compare(left.bytes.buffer, right.bytes.buffer, left.bytes.count)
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
            current       >>= 7
            index         += 1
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
            let signed = value.scalarSignedValue()
            var zigzag: u64
            if signed >= 0
            {
                zigzag = cast(u64, signed) * 2
            }
            else
            {
                zigzag = cast(u64, -(signed + 1)) * 2 + 1
            }

            try appendValueHeader(output, 3, varintWidth(zigzag))
            try appendBoundedVarint(output, zigzag)

        case .Unsigned:
            let unsigned = value.scalarUnsignedValue()
            try appendValueHeader(output, 4, varintWidth(unsigned))
            try appendBoundedVarint(output, unsigned)

        case .Float32:
            try appendValueHeader(output, 5, 4)
            try ensureOutputCapacity(output, 4)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(value.scalarFloat32Bits())

        case .Float64:
            try appendValueHeader(output, 6, 8)
            try ensureOutputCapacity(output, 8)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(value.scalarFloat64Bits())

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

    private func packedArraySubtype(value: *const Value)->u8 fail
    {
        if not value.count()
        {
            return PackedUnsupported
        }

        if value.hasLegacyArrayEncoding()
        {
            return PackedUnsupported
        }

        let first = value.packedArrayItemKind()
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

        return subtype
    }

    private func writePackedArrayPayload(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth, payloadStart: u64, subtype: u8) fail
    {
        let count = value.count()
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin packed array count is invalid"}
        }

        if depth + 1 > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit or count > nodeLimit - state.nodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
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
            let byteCount = (count + 7) / 8
            try ensureOutputCapacity(output, byteCount)
            try ensurePayloadCapacity(output, payloadStart, byteCount)
            let destination = output.emplaceAddress(cast(u32, byteCount))
            let fullBytes   = count / 8
            for byteIndex in fullBytes
            {
                let base   = byteIndex * 8
                var packed = 0_u8
                if items[base].scalarBooleanValue()
                {
                    packed |= 1
                }

                if items[base + 1].scalarBooleanValue()
                {
                    packed |= 2
                }

                if items[base + 2].scalarBooleanValue()
                {
                    packed |= 4
                }

                if items[base + 3].scalarBooleanValue()
                {
                    packed |= 8
                }

                if items[base + 4].scalarBooleanValue()
                {
                    packed |= 16
                }

                if items[base + 5].scalarBooleanValue()
                {
                    packed |= 32
                }

                if items[base + 6].scalarBooleanValue()
                {
                    packed |= 64
                }

                if items[base + 7].scalarBooleanValue()
                {
                    packed |= 128
                }

                destination[byteIndex] = packed
            }

            let tailCount = count - fullBytes * 8
            if tailCount
            {
                let base   = fullBytes * 8
                var packed = 0_u8
                for bit in tailCount
                {
                    if items[base + bit].scalarBooleanValue()
                    {
                        packed |= cast(u8, 1_u32 << cast(u32, bit))
                    }
                }

                destination[fullBytes] = packed
            }

        case PackedSigned:
            for index in items.count
            {
                let signed = items[index].scalarSignedValue()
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
                try appendPayloadVarint(output, payloadStart, items[index].scalarUnsignedValue())
            }

        case PackedFloat32:
            let byteCount = count * 4
            try ensureOutputCapacity(output, byteCount)
            try ensurePayloadCapacity(output, payloadStart, byteCount)
            let destination = output.emplaceAddress(cast(u32, byteCount))
            for index in items.count
            {
                var bits = Math.nativeToLittleEndian(items[index].scalarFloat32Bits())
                Memory.copy(destination + index * 4, ref bits, 4)
            }

        case PackedFloat64:
            let byteCount = count * 8
            try ensureOutputCapacity(output, byteCount)
            try ensurePayloadCapacity(output, payloadStart, byteCount)
            let destination = output.emplaceAddress(cast(u32, byteCount))
            for index in items.count
            {
                var bits = Math.nativeToLittleEndian(items[index].scalarFloat64Bits())
                Memory.copy(destination + index * 8, ref bits, 8)
            }

        case PackedText:
            for index in items.count
            {
                let bytes = try items[index].textBytes()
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

    private func reserveVarint(output: *Array!{u8}) fail
    {
        // Backpatch reservations are transient and bounded by the maximum nesting depth.
        if output.count > MaxDocumentBytes + TemporaryPrefixBytes - 10
        {
            fail SerializationError{"TagBin document exceeds the document limit"}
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

    // Reads short varints directly from the input slice and keeps TagBin's stricter wire checks.
    private func readVarint(source: *ByteStream)->u64 fail
    {
        let remaining = source.length() - source.position()
        if not remaining
        {
            fail SerializationError{"TagBin varint is truncated"}
        }

        let bytes = source.remainingBytes()
        let first = bytes[0]
        if first < 0x80
        {
            source.advance(1)
            return first
        }

        let ordinary = Math.min(remaining, 9_u64)
        var value    = cast(u64, first & 0x7F)
        for index in 1 until ordinary
        {
            let byte = bytes[index]
            value |= cast(u64, byte & 0x7F) << (index * 7)
            if byte < 0x80
            {
                source.advance(index + 1)
                if byte == 0
                {
                    fail SerializationError{"TagBin contains a noncanonical varint"}
                }

                return value
            }
        }

        source.advance(ordinary)
        if remaining <= ordinary
        {
            fail SerializationError{"TagBin varint is truncated"}
        }

        let last = bytes[9]
        source.advance(1)
        if last > 1
        {
            fail SerializationError{"TagBin varint exceeds u64"}
        }

        if last == 0
        {
            fail SerializationError{"TagBin contains a noncanonical varint"}
        }

        return value | (cast(u64, last) << 63)
    }

    // Reads a canonical varint from a borrowed payload slice using a local cursor.
    private func readSliceVarint(bytes: [..] const u8, cursor: *u64)->u64 fail
    {
        let start = deref cursor
        if start >= bytes.count
        {
            fail SerializationError{"TagBin varint is truncated"}
        }

        let first = bytes[start]
        if first < 0x80
        {
            deref cursor = start + 1
            return first
        }

        var value = cast(u64, first & 0x7F)
        var index = 1_u64
        while index < 9
        {
            if start + index >= bytes.count
            {
                fail SerializationError{"TagBin varint is truncated"}
            }

            let byte = bytes[start + index]
            value |= cast(u64, byte & 0x7F) << (index * 7)
            if byte < 0x80
            {
                if byte == 0
                {
                    fail SerializationError{"TagBin contains a noncanonical varint"}
                }

                deref cursor = start + index + 1
                return value
            }

            index += 1
        }

        if start + 9 >= bytes.count
        {
            fail SerializationError{"TagBin varint is truncated"}
        }

        let last = bytes[start + 9]
        if last > 1
        {
            fail SerializationError{"TagBin varint exceeds u64"}
        }

        if last == 0
        {
            fail SerializationError{"TagBin contains a noncanonical varint"}
        }

        deref cursor = start + 10
        return value | (cast(u64, last) << 63)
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

            backpatchVarint(output, lengthOffset, fieldStart, wireLength)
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

    private func writeValue(output: *Array!{u8}, value: *const Value, state: *EncodeState, depth: u64) fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        state.nodes += 1
        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        if value.hasLegacyArrayEncoding()
        {
            let count = value.count()
            if count > MaxItems or depth + 1 > MaxDepth
            {
                fail SerializationError{"TagBin preserved array exceeds item or depth limits"}
            }
        }

        if try writeScalarValue(output, value)
        {
            return
        }

        var kind: u8
        switch value.valueKind()
        {
        case .Null:
            kind = 0

        case .Boolean:
            kind = value.scalarBooleanValue() ? 2 : 1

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
                fail SerializationError{"TagBin opaque value kind is assigned"}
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
            let signed = value.scalarSignedValue()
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
            try appendBoundedVarint(output, value.scalarUnsignedValue())

        case .Float32:
            let bits = value.scalarFloat32Bits()
            try ensureOutputCapacity(output, 4)
            try ensurePayloadCapacity(output, payloadStart, 4)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(bits)

        case .Float64:
            let bits = value.scalarFloat64Bits()
            try ensureOutputCapacity(output, 8)
            try ensurePayloadCapacity(output, payloadStart, 8)
            var stream = ByteStream.openWrite(output)
            stream.setPosition(output.count)
            stream.writeLittleEndian(bits)

        case .Text:
            let bytes = try value.textBytes()
            if bytes.count > MaxStringBytes
            {
                fail SerializationError{"TagBin text exceeds the string limit"}
            }

            try appendValueBytes(output, payloadStart, bytes)

        case .Bytes:
            try appendValueBytes(output, payloadStart, try value.bytesView())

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
                fail SerializationError{"TagBin map exceeds the item limit"}
            }

            let mapEntries         = try value.mapEntries()
            var textOnly           = true
            var textSorted         = true
            var previousTextKey: TextKeyRef = {bytes: cast([..] const u8, ""), index: 0_u64}
            var hasPreviousTextKey = false
            for index in mapEntries.count
            {
                let key = ref mapEntries[index].key
                if key.valueKind() != .Text
                {
                    textOnly = false
                    break
                }

                let keyRef = TextKeyRef{bytes: expect key.textBytes(), index: index}
                if hasPreviousTextKey and compareTextKeyRefs(previousTextKey, keyRef) >= 0
                {
                    textSorted = false
                }

                previousTextKey    = keyRef
                hasPreviousTextKey = true
            }

            if textOnly and textSorted
            {
                try appendBoundedVarint(output, mapEntries.count)
                for index in mapEntries.count
                {
                    let entry = ref mapEntries[index]
                    try writeValue(output, ref entry.key, state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                    try writeValue(output, ref entry.value, state, depth + 1)
                    try ensurePayloadCapacity(output, payloadStart, 0)
                }
            }
            else if textOnly
            {
                var order: Array!{TextKeyRef}
                order.reserve(mapEntries.count)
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
                        fail SerializationError{"TagBin map contains duplicate encoded keys"}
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
                var encodedKeys: Array!{u8}
                var entries:     Array!{EncodedMapEntry}
                var order:       Array!{u64}

                // Every encoded key needs at least a kind byte and a length byte; count is capped above.
                encodedKeys.reserve(mapEntries.count * 2)
                entries.reserve(mapEntries.count)
                order.reserve(mapEntries.count)
                var encodedKeyBytes = 0_u64
                for index in mapEntries.count
                {
                    let entry    = ref mapEntries[index]
                    let keyStart = encodedKeys.count
                    try writeValue(ref encodedKeys, ref entry.key, state, depth + 1)
                    let keyLength = encodedKeys.count - keyStart
                    if keyLength > MaxDocumentBytes - encodedKeyBytes
                    {
                        fail SerializationError{"TagBin encoded map keys exceed the document limit"}
                    }

                    encodedKeyBytes += keyLength
                    entries.add(EncodedMapEntry{start: keyStart, length: keyLength, index: index})
                    order.add(index)
                }

                let keyBytes = encodedKeys.toSlice()
                order.sort(func|entries = ref entries, keyBytes = keyBytes|(left, right: u64)->s32 =>
                           compareBytes(keyBytes[entries[left].start until entries[left].start + entries[left].length],
                                        keyBytes[entries[right].start until entries[right].start + entries[right].length]))
                try appendBoundedVarint(output, value.count())
                var previousIndex = 0_u64
                var hasPrevious   = false
                for index in order.count
                {
                    let entry = ref entries[order[index]]
                    if hasPrevious and
                       compareBytes(keyBytes[entries[previousIndex].start until entries[previousIndex].start + entries[previousIndex].length],
                                    keyBytes[entry.start until entry.start + entry.length]) == 0
                    {
                        fail SerializationError{"TagBin map contains duplicate encoded keys"}
                    }

                    try appendValueBytes(output, payloadStart, keyBytes[entry.start until entry.start + entry.length])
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
                    fail SerializationError{"TagBin opaque packed array header is truncated"}
                }

                let subtype = packedInput.readU8()
                if subtype <= PackedText
                {
                    fail SerializationError{"TagBin opaque packed subtype is assigned"}
                }

                let count = try readVarint(ref packedInput)
                if not count or count > MaxItems
                {
                    fail SerializationError{"TagBin opaque packed array count is invalid"}
                }

                if depth + 1 > MaxDepth
                {
                    fail SerializationError{"TagBin nesting depth exceeds the limit"}
                }

                if state.nodes > nodeLimit or count > nodeLimit - state.nodes
                {
                    fail SerializationError{"TagBin node count exceeds the limit"}
                }

                state.nodes += count
            }

            try appendValueBytes(output, payloadStart, payload)
        }

        let payloadLength = output.count - payloadStart
        if payloadLength > MaxValueBytes
        {
            fail SerializationError{"TagBin value exceeds the value limit"}
        }

        backpatchVarint(output, lengthOffset, payloadStart, payloadLength)
    }

    private func decodeRecordBody(stream: *ByteStream, state: *DecodeState, depth: u64, typeId: Guid128, schemaVersion: u32)->Value fail
    {
        let count = try readVarint(stream)
        if count > MaxItems or count > (stream.length() - stream.position()) / 4
        {
            fail SerializationError{"TagBin record count or framing is invalid"}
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
                fail SerializationError{"TagBin record field framing is invalid"}
            }

            previous = id
            let fieldBytes = stream.remainingBytes()[until length]
            stream.advance(length)
            var fieldStream = ByteStream.openRead(fieldBytes)
            var field       = try decodeValue(ref fieldStream, state, depth + 1)
            if fieldStream.position() != fieldStream.length()
            {
                fail SerializationError{"TagBin field contains trailing value bytes"}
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
            fail SerializationError{"TagBin packed array header is truncated"}
        }

        let subtype = input.readU8()
        let count   = try readVarint(input)
        if not count or count > MaxItems
        {
            fail SerializationError{"TagBin packed array count is invalid"}
        }

        if depth + 1 > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit or count > nodeLimit - state.nodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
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
        var itemKind: ValueKind
        switch subtype
        {
        case PackedBool:     itemKind = .Boolean
        case PackedSigned:   itemKind = .Signed
        case PackedUnsigned: itemKind = .Unsigned
        case PackedFloat32:  itemKind = .Float32
        case PackedFloat64:  itemKind = .Float64
        case PackedText:     itemKind = .Text
        }

        try result.reservePackedArrayItems(count, itemKind)
        switch subtype
        {
        case PackedBool:
            let byteCount = count / 8 + (count % 8 ? 1 : 0)
            if byteCount != input.length() - input.position()
            {
                fail SerializationError{"TagBin packed boolean array length is invalid"}
            }

            let dataStart = input.position()
            if count % 8
            {
                let lastByte  = payload[dataStart + byteCount - 1]
                let validBits = cast(u8, (1_u32 << cast(u32, count % 8)) - 1)
                if lastByte & (0xFF_u8 ^ validBits)
                {
                    fail SerializationError{"TagBin packed boolean array has nonzero padding bits"}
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
            let packedBytes  = input.remainingBytes()
            var packedCursor = 0_u64
            var index        = 0_u64
            while index < count
            {
                let encoded = try readSliceVarint(packedBytes, ref packedCursor)
                let decoded = cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
                result.appendSignedItem(decoded)
                index += 1
            }

            input.advance(packedCursor)

        case PackedUnsigned:
            let packedBytes  = input.remainingBytes()
            var packedCursor = 0_u64
            var index        = 0_u64
            while index < count
            {
                result.appendUnsignedItem(try readSliceVarint(packedBytes, ref packedCursor))
                index += 1
            }

            input.advance(packedCursor)

        case PackedFloat32:
            if count > (input.length() - input.position()) / 4 or
               count * 4 != input.length() - input.position()
            {
                fail SerializationError{"TagBin packed binary32 array length is invalid"}
            }

            var index = 0_u64
            while index < count
            {
                let bits = try input.readLittleEndian!{u32}()
                result.appendFloat32BitsItem(bits)
                index += 1
            }

        case PackedFloat64:
            if count > (input.length() - input.position()) / 8 or
               count * 8 != input.length() - input.position()
            {
                fail SerializationError{"TagBin packed binary64 array length is invalid"}
            }

            var index = 0_u64
            while index < count
            {
                let bits = try input.readLittleEndian!{u64}()
                result.appendFloat64BitsItem(bits)
                index += 1
            }

        case PackedText:
            var index = 0_u64
            while index < count
            {
                let stringLength = try readVarint(input)
                if stringLength > MaxStringBytes or stringLength > input.length() - input.position()
                {
                    fail SerializationError{"TagBin packed text length is invalid"}
                }

                let bytes = input.remainingBytes()[until stringLength]
                if not TagBin.fastIsValidText(bytes)
                {
                    fail SerializationError{"TagBin packed text is invalid UTF-8"}
                }

                try chargeDecodedAllocation(state, stringLength)
                result.appendValidatedTextItem(cast(string, bytes))
                input.advance(stringLength)
                index += 1
            }

        default:
            fail SerializationError{"TagBin packed array subtype is unsupported"}
        }

        if input.position() != input.length()
        {
            fail SerializationError{"TagBin packed array payload contains trailing bytes"}
        }

        return result
    }

    private func decodeValue(stream: *ByteStream, state: *DecodeState, depth: u64)->Value fail
    {
        if depth > MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        state.nodes += 1
        let nodeLimit = state.maxNodes ? state.maxNodes : MaxNodes
        if state.nodes > nodeLimit
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        let kind   = stream.readU8()
        let length = try readVarint(stream)
        if length > MaxValueBytes or length > stream.length() - stream.position()
        {
            fail SerializationError{"TagBin value length is invalid"}
        }

        let payload = stream.remainingBytes()[until length]
        stream.advance(length)
        if kind == 3 or kind == 4
        {
            var cursor  = 0_u64
            let encoded = try readSliceVarint(payload, ref cursor)
            if cursor != length
            {
                fail SerializationError{"TagBin integer payload has trailing bytes"}
            }

            if kind == 3
            {
                let decoded = cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
                return Value.fromS64(decoded)
            }

            return Value.fromU64(encoded)
        }

        var input = ByteStream.openRead(payload)
        switch kind
        {
        case 0:
            if length
            {
                fail SerializationError{"TagBin null payload must be empty"}
            }

            var node = Value.nullValue()
            return #move node

        case 1, 2:
            if length
            {
                fail SerializationError{"TagBin boolean payload must be empty"}
            }

            var node = Value.fromBool(kind == 2)
            return #move node

        case 5:
            if length != 4
            {
                fail SerializationError{"TagBin binary32 payload must contain four bytes"}
            }

            let bits = try input.readLittleEndian!{u32}()
            var node = Value.fromF32(cast #bit (f32, bits))
            return #move node

        case 6:
            if length != 8
            {
                fail SerializationError{"TagBin binary64 payload must contain eight bytes"}
            }

            let bits = try input.readLittleEndian!{u64}()
            var node = Value.fromF64(cast #bit (f64, bits))
            return #move node

        case 7:
            if length > MaxStringBytes or not TagBin.fastIsValidText(payload)
            {
                fail SerializationError{"TagBin text is invalid or exceeds the string limit"}
            }

            try chargeDecodedAllocation(state, length)
            var node = Value.fromValidatedText(cast(string, payload))
            return #move node

        case 8:
            try chargeDecodedAllocation(state, length)
            var node = Value.fromBytes(payload)
            return #move node

        case 9:
            let count = try readVarint(ref input)
            if count > MaxItems or count > (input.length() - input.position()) / 2
            {
                fail SerializationError{"TagBin array count or framing is invalid"}
            }

            var result = Value.array()
            try chargeDecodedElements(state, count, #sizeof(Value))
            try result.reserveArrayItems(count)
            var itemKind      = ValueKind.Null
            var itemKindState = 0_u8
            var index         = 0_u64
            while index < count
            {
                var item = try decodeValue(ref input, state, depth + 1)
                let kind = item.valueKind()
                if not itemKindState
                {
                    itemKind      = kind
                    itemKindState = 1
                }
                else if itemKindState == 1 and itemKind != kind
                {
                    itemKindState = 0xFF
                }

                result.appendDecodedArrayItem(#move item)
                index += 1
            }

            if input.position() != length
            {
                fail SerializationError{"TagBin array payload has trailing bytes"}
            }

            result.setDecodedArrayItemKind(itemKind, itemKindState)
            result.markLegacyArrayEncoding()
            return #move result

        case 10:
            let count = try readVarint(ref input)
            if count > MaxItems or count > (input.length() - input.position()) / 4
            {
                fail SerializationError{"TagBin map count or framing is invalid"}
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
                        fail SerializationError{"TagBin map keys are duplicate or unsorted"}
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
                fail SerializationError{"TagBin map payload has trailing bytes"}
            }

            return #move result

        case 11:
            if length < 16
            {
                fail SerializationError{"TagBin nested record header is truncated"}
            }

            var typeId: Guid128
            Memory.copy(ref typeId.bytes, payload.buffer, 16)
            input.advance(16)
            let version = try readVarint(ref input)
            if version > Swag.U32.Max
            {
                fail SerializationError{"TagBin schema version exceeds u32"}
            }

            var result = try decodeRecordBody(ref input, state, depth, typeId, cast(u32, version))
            if input.position() != length
            {
                fail SerializationError{"TagBin nested record payload contains trailing bytes"}
            }

            return #move result

        case 12:
            if length < 16
            {
                fail SerializationError{"TagBin extension header is truncated"}
            }

            var typeId: Guid128
            Memory.copy(ref typeId.bytes, payload.buffer, 16)
            input.advance(16)
            let version = try readVarint(ref input)
            if version > Swag.U32.Max
            {
                fail SerializationError{"TagBin schema version exceeds u32"}
            }

            let extensionBytes = input.remainingBytes()
            try chargeDecodedAllocation(state, extensionBytes.count)
            var node = try Value.extension(typeId, cast(u32, version), extensionBytes)
            return #move node

        case PackedArrayKind:
            return try decodePackedArray(ref input, state, depth, payload)

        default:
            try chargeDecodedAllocation(state, length)
            var node = try Value.opaque(kind, payload)
            return #move node
        }
    }

    // Decodes one self-delimiting value node. Typed readers use this only to validate or retain
    // fields unknown to their schema; known values use direct cursor reads into the destination.
    internal func decodeValueBytes(bytes: [..] const u8, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        if not bytes.count or bytes.count > MaxValueBytes
        {
            fail SerializationError{"TagBin value length is invalid"}
        }

        var stream = ByteStream.openRead(bytes)
        var state: DecodeState
        state.maxNodes = MaxNodes
        state.maxAllocationBytes = maxDecodedAllocationBytes
        let value = try decodeValue(ref stream, ref state, 0)
        if stream.position() != stream.length()
        {
            fail SerializationError{"TagBin value contains trailing bytes"}
        }

        return value
    }

    // Validates an unknown value while sharing the document node budget with the direct reader.
    internal func decodeValueBytesWithBudget(bytes: [..] const u8, nodeCount: *u64, depth: u64, maxNodes: u64 = MaxNodes, maxDecodedAllocationBytes: u64 = MaxDecodedAllocationBytes)->Value fail
    {
        if not bytes.count or bytes.count > MaxValueBytes
        {
            fail SerializationError{"TagBin value length is invalid"}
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
            fail SerializationError{"TagBin value contains trailing bytes"}
        }

        return value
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
            fail SerializationError{"TagBin value contains trailing bytes"}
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
            fail SerializationError{"TagBin document exceeds the document limit"}
        }

        header.setPosition(36)
        header.writeLittleEndian(payloadLength)
        header.writeLittleEndian(Hash.crc32c(result.toSlice()[HeaderSize until result.count]))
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
        if bytes.count < HeaderSize or bytes.count > MaxDocumentBytes
        {
            fail SerializationError{"TagBin document length is invalid"}
        }

        if not hasSignature(bytes)
        {
            fail SerializationError{"TagBin magic is invalid"}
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
            fail SerializationError{"TagBin version or flags are unsupported"}
        }

        var typeId: Guid128
        Memory.copy(ref typeId.bytes, bytes.buffer + 16, 16)
        if typeId.isNull()
        {
            fail SerializationError{"TagBin root type ID cannot be null"}
        }

        stream.advance(16)
        let version       = try stream.readLittleEndian!{u32}()
        let payloadLength = try stream.readLittleEndian!{u64}()
        let checksum      = try stream.readLittleEndian!{u32}()
        if payloadLength != stream.length() - stream.position()
        {
            fail SerializationError{"TagBin payload length does not match the document"}
        }

        let payload = stream.remainingBytes()
        if Hash.crc32c(payload) != checksum
        {
            fail SerializationError{"TagBin payload checksum does not match"}
        }

        var payloadStream = ByteStream.openRead(payload)
        var state: DecodeState
        state.maxNodes = MaxNodes
        state.maxAllocationBytes = MaxDecodedAllocationBytes
        let result = try decodeRecordBody(ref payloadStream, ref state, 0, typeId, version)
        if payloadStream.position() != payloadStream.length()
        {
            fail SerializationError{"TagBin root payload contains trailing bytes"}
        }

        return result
    }
}
