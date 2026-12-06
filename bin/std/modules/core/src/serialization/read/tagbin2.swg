#global namespace Serialization
#global namespace Read
#global public

using Swag, Core.Errors

#[Swag.NoDoc]
public struct TagBin2FieldRange
{
    id:    u32
    start: u64
    end:   u64
}

#[Swag.NoDoc]
public struct TagBin2ValueFrame
{
    kind:          u8
    end:           u64
    packedCode:    u8
    packedCount:   u64
    packedIndex:   u64
    packedStart:   u64
    packedElement: bool
}

#[Swag.NoDoc]
public struct TagBin2SelectedField
{
    id:    u32
    end:   u64
    found: bool
}

#[Swag.NoDoc]
public struct TagBin2RecordFrame
{
    typeId:            Guid128
    version:           u32
    end:               u64
    rangeStart:        u64
    rangeCount:        u64
    fieldCursor:       u64
    fieldCount:        u64
    fieldsStart:       u64
    streamRemaining:   u64
    streamPrevious:    u64
    streamProcessedId: u64
    lastRequestedId:   u32
    pendingField:      TagBin2FieldRange
    hasRequestedId:    bool
    hasPendingField:   bool
    streaming:         bool
    plan:              const *Serialization.TagBin2Plan?
    sidecar:           *Array!{Serialization.UnknownField}?
}

// Direct cursor reader for TagBin v2. Record indexes contain only field byte ranges; values
// remain in the borrowed document and are decoded directly into the destination.
#[Swag.Opaque]
// Reads TagBin v2 records directly into reflected structs from a borrowed document slice.
struct TagBin2
{
    private
    {
        input:           const [..]u8?
        stream:          ByteStream
        expectedRoot:    const *Swag.TypeInfoStruct?
        cachedPlanType:  const *Swag.TypeInfoStruct?
        cachedPlan:      const *Serialization.TagBin2Plan?
        rootTypeId:      Guid128
        rootVersion:     u32
        rootEnd:         u64
        rootPending:     bool
        values:          Array!{TagBin2ValueFrame}
        records:         Array!{TagBin2RecordFrame}
        fieldRanges:     Array!{TagBin2FieldRange}
        selectedFields:  Array!{TagBin2SelectedField}
        sequenceCounts:  Array!{u64}
        fieldNodeCount:  u64
        valueNodes:      u64
        allocationBytes: u64
        badValueEnd:     bool
    }
}

impl TagBin2
{
    private mtd planFor(type: const *Swag.TypeInfoStruct)->const *Serialization.TagBin2Plan fail
    {
        if .cachedPlanType == type and .cachedPlan
        {
            return .cachedPlan
        }

        let plan = try Serialization.tagBin2PlanFor(type)
        .cachedPlanType = type
        .cachedPlan     = plan
        return plan
    }

    #[Swag.NoDoc]
    public mtd chargeAllocation(requestedBytes: u64) fail
    {
        try Serialization.TagBin2.chargeDecodedAllocationBudget(&.allocationBytes, requestedBytes)
    }

    #[Swag.NoDoc]
    public mtd chargeElements(count, elementSize: u64) fail
    {
        if elementSize and count > Swag.U64.Max / elementSize
        {
            fail SerializationError{"TagBin v2 decoded allocation budget exceeded"}
        }

        try .chargeAllocation(count * elementSize)
    }

    private mtd activeLimit()->u64
    {
        var result = .rootEnd
        if not result
        {
            result = .stream.length()
        }

        if not .values.isEmpty()
        {
            result = Math.min(result, .values.back().end)
        }

        if not .selectedFields.isEmpty()
        {
            let selected = .selectedFields.back()
            if selected.found
            {
                result = Math.min(result, selected.end)
            }
        }

        return result
    }

    #[Swag.NoDoc]
    mtd readBoundedVarint(end: u64)->u64 fail
    {
        var value = 0_u64
        var index = 0_u32
        while index < 10
        {
            if .stream.position() >= end
            {
                fail SerializationError{"TagBin v2 varint is truncated"}
            }

            let byte = .stream.readU8()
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

    // Reads a packed s32 ZigZag value without carrying the wider u64 bounds through
    // the common static integer-array path.
    private mtd readPackedS32Varint(bytes: const [..]u8, cursor: *u64)->u32 fail
    {
        if cursor[] >= bytes.count
        {
            fail SerializationError{"TagBin v2 varint is truncated"}
        }

        let firstPosition = cursor[]
        let first         = bytes.buffer[firstPosition]
        cursor[] = firstPosition + 1
        if first < 0x80
        {
            return first
        }

        if firstPosition + 1 >= bytes.count
        {
            fail SerializationError{"TagBin v2 varint is truncated"}
        }

        let second = bytes.buffer[firstPosition + 1]
        cursor[] = firstPosition + 2
        if second < 0x80
        {
            if second == 0
            {
                fail SerializationError{"TagBin v2 contains a noncanonical varint"}
            }

            return cast(u32, first & 0x7F) | (cast(u32, second) << 7)
        }

        var value = cast(u32, first & 0x7F) | (cast(u32, second & 0x7F) << 7)
        var index = 2_u32
        while index < 5
        {
            if cursor[] >= bytes.count
            {
                fail SerializationError{"TagBin v2 varint is truncated"}
            }

            let byte = bytes.buffer[cursor[]]
            cursor[] += 1
            if index == 4 and byte > 0x0F
            {
                fail SerializationError{"TagBin v2 packed s32 varint exceeds u32"}
            }

            value |= cast(u32, byte & 0x7F) << (index * 7)
            if byte < 0x80
            {
                if byte == 0
                {
                    fail SerializationError{"TagBin v2 contains a noncanonical varint"}
                }

                return value
            }

            index += 1
        }

        fail SerializationError{"TagBin v2 packed s32 varint is too long"}
    }

    private mtd findField(record: *TagBin2RecordFrame, id: u32)->const *TagBin2FieldRange?
    {
        // The direct typed decoder walks cached plan fields in ascending stable-ID
        // order, matching the canonical ordering of ranges in the document. Reuse a
        // per-record cursor for that common path; retain binary search for callers
        // that request fields out of order or repeat an ID.
        if record.fieldCursor == 0 or
           .fieldRanges[record.rangeStart + record.fieldCursor - 1].id < id
        {
            var index = record.fieldCursor
            while index < record.rangeCount and
                  .fieldRanges[record.rangeStart + index].id < id
            {
                index += 1
            }

            record.fieldCursor = index
            if index < record.rangeCount and
               .fieldRanges[record.rangeStart + index].id == id
            {
                record.fieldCursor = index + 1
                return .fieldRanges.storage() + record.rangeStart + index
            }

            return null
        }

        var low  = 0_u64
        var high = record.rangeCount
        while low < high
        {
            let middle = low + (high - low) / 2
            if .fieldRanges[record.rangeStart + middle].id < id
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        if low < record.rangeCount and .fieldRanges[record.rangeStart + low].id == id
        {
            return .fieldRanges.storage() + record.rangeStart + low
        }

        return null
    }

    private mtd openRecord(typeId: Guid128, version: u32, end: u64, plan: const *Serialization.TagBin2Plan)->TagBin2RecordFrame fail
    {
        let count = try .readBoundedVarint(end)

        // A field needs at least four bytes: a one-byte ID, one-byte frame length,
        // and a minimum two-byte encoded value (kind plus its payload length).
        if count > Serialization.TagBin2.MaxItems or count > (end - .stream.position()) / 4
        {
            fail SerializationError{Errors.mkString(Format.toString("TagBin v2 record count/framing invalid: count [[%]], position [[%]], end [[%]]",
                                                                    count,
                                                                    .stream.position(),
                                                                    end))}
        }

        var record: TagBin2RecordFrame
        record.typeId            = typeId
        record.version           = version
        record.end               = end
        record.rangeStart        = .fieldRanges.count
        record.rangeCount        = count
        record.fieldCursor       = 0
        record.fieldCount        = count
        record.fieldsStart       = .stream.position()
        record.streamRemaining   = count
        record.streamPrevious    = 0
        record.streamProcessedId = 0
        record.lastRequestedId   = 0
        record.hasPendingField   = false
        record.hasRequestedId    = false
        record.streaming         = not plan.hasISerialize
        record.plan              = plan
        if .fieldNodeCount > Serialization.TagBin2.MaxNodes or
           count > Serialization.TagBin2.MaxNodes - .fieldNodeCount
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        .fieldNodeCount += count
        if record.streaming
        {
            return record
        }

        try .chargeElements(count, #typeof(TagBin2FieldRange).sizeof)
        .fieldRanges.reserve(.fieldRanges.count + count)
        var previous = 0_u64
        for count
        {
            let id     = try .readBoundedVarint(end)
            let length = try .readBoundedVarint(end)
            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > Serialization.TagBin2.MaxValueBytes or
               length > end - .stream.position()
            {
                fail SerializationError{"TagBin v2 record field framing is invalid"}
            }

            previous = id
            let start = .stream.position()
            .fieldRanges.add({id: cast(u32, id), start: start, end: start + length})
            .stream.advance(length)
        }

        if .stream.position() != end
        {
            fail SerializationError{"TagBin v2 record payload contains trailing bytes"}
        }

        return record
    }

    private mtd loadStreamingField(record: *TagBin2RecordFrame)->bool fail
    {
        if record.hasPendingField
        {
            return true
        }

        if not record.streamRemaining
        {
            return false
        }

        let id     = try .readBoundedVarint(record.end)
        let length = try .readBoundedVarint(record.end)
        if not id or
           id > Swag.U32.Max or
           id <= record.streamPrevious or
           length > Serialization.TagBin2.MaxValueBytes or
           length > record.end - .stream.position()
        {
            fail SerializationError{"TagBin v2 record field framing is invalid"}
        }

        record.streamPrevious  = id
        record.streamRemaining -= 1
        record.pendingField    = {id: cast(u32, id), start: .stream.position(),
                                  end: .stream.position() + length}
        record.hasPendingField = true
        return true
    }

    private mtd discardUnknownField(record: *TagBin2RecordFrame,
                                    field: TagBin2FieldRange) fail
    {
        let source = unwrap .input
        let raw    = source[field.start until field.end]
        var value  = try Serialization.TagBin2.decodeValueBytesWithSharedBudget(raw,
                                                                                &.valueNodes,
                                                                                &.allocationBytes,
                                                                                .records.count)
        if record.sidecar
        {
            try .chargeAllocation(#typeof(Serialization.UnknownField).sizeof)
            var entry = Serialization.UnknownField{id: field.id, value: #move value}
            record.sidecar.add(#move entry)
        }
    }

    private mtd indexStreamingRecord(record: *TagBin2RecordFrame) fail
    {
        let savedPosition = .stream.position()
        .stream.setPosition(record.fieldsStart)
        try .chargeElements(record.fieldCount, #typeof(TagBin2FieldRange).sizeof)
        .fieldRanges.reserve(.fieldRanges.count + record.fieldCount)

        let plan     = unwrap record.plan
        var previous = 0_u64
        for record.fieldCount
        {
            let id     = try .readBoundedVarint(record.end)
            let length = try .readBoundedVarint(record.end)
            if not id or
               id > Swag.U32.Max or
               id <= previous or
               length > Serialization.TagBin2.MaxValueBytes or
               length > record.end - .stream.position()
            {
                fail SerializationError{"TagBin v2 record field framing is invalid"}
            }

            previous = id
            let field = {id: cast(u32, id), start: .stream.position(),
                         end: .stream.position() + length}
            .fieldRanges.add(field)
            if id > record.streamProcessedId and not plan.fieldById(field.id)
            {
                try .discardUnknownField(record, field)
            }

            .stream.advance(length)
        }

        if .stream.position() != record.end
        {
            fail SerializationError{"TagBin v2 record payload contains trailing bytes"}
        }

        .stream.setPosition(savedPosition)
        record.streaming   = false
        record.rangeCount  = record.fieldCount
        record.fieldCursor = 0
    }

    #[Swag.NoDoc]
    mtd finishStruct() fail
    {
        if .records.isEmpty() or not .records.back().streaming
        {
            return
        }

        let record = .records.backPtr()
        let plan   = unwrap record.plan
        while try .loadStreamingField(record)
        {
            let field = record.pendingField
            if not plan.fieldById(field.id)
            {
                try .discardUnknownField(record, field)
            }

            .stream.setPosition(field.end)
            record.streamProcessedId = field.id
            record.hasPendingField   = false
        }

        if .stream.position() != record.end
        {
            fail SerializationError{"TagBin v2 record payload contains trailing bytes"}
        }
    }

    // Exposes the current frame to the generic native reader implementation.
    #[Swag.NoDoc]
    mtd currentValue()->{kind: u8, end: u64, packedCode: u8, packedCount: u64, packedIndex: u64, packedStart: u64, packedElement: bool} fail
    {
        if .values.isEmpty()
        {
            fail SerializationError{"TagBin v2 value context is missing"}
        }

        let value = .values.back()
        return {kind: value.kind, end: value.end, packedCode: value.packedCode,
                packedCount: value.packedCount, packedIndex: value.packedIndex,
                packedStart: value.packedStart, packedElement: value.packedElement}
    }

    #[Swag.NoDoc]
    mtd setExpectedRootType(type: typeinfo) fail
    {
        if not Reflection.isStruct(type)
        {
            fail SerializationError{"TagBin v2 root must be a struct"}
        }

        .expectedRoot = assume cast(const *Swag.TypeInfoStruct, type)
    }

    #[Swag.NoDoc]
    mtd startRead(input: const [..]u8) fail
    {
        .input        = input
        .stream       = ByteStream.openRead(input)
        .expectedRoot = null
        .values.clear()
        .records.clear()
        .fieldRanges.clear()
        .selectedFields.clear()
        .sequenceCounts.clear()
        .fieldNodeCount  = 0
        .valueNodes      = 0
        .allocationBytes = 0
        .rootEnd         = 0
        .rootPending     = false
        .badValueEnd     = false
    }

    #[Swag.NoDoc]
    mtd beginRoot() fail
    {
        let expected = .expectedRoot
        .expectedRoot = null
        let input = unwrap .input
        if input.count < Serialization.TagBin2.HeaderSize or
           input.count > Serialization.TagBin2.MaxDocumentBytes
        {
            fail SerializationError{"TagBin v2 document length is invalid"}
        }

        if not Slice.equals(input[until 8], "SWAGTB2\0")
        {
            fail SerializationError{"TagBin v2 magic is invalid"}
        }

        .stream.advance(8)
        let major = try .stream.readLittleEndian!{u16}()
        let minor = try .stream.readLittleEndian!{u16}()
        let flags = try .stream.readLittleEndian!{u32}()

        // Major-2 minor versions are additive-only and retain this core framing grammar.
        // Unknown header flags remain reserved and invalid for major 2.
        discard minor
        if major != 2 or flags
        {
            fail SerializationError{"TagBin v2 version or flags are unsupported"}
        }

        Memory.copy(&.rootTypeId.bytes, input.buffer + 16, 16)
        if .rootTypeId.isNull()
        {
            fail SerializationError{"TagBin v2 root type ID cannot be null"}
        }

        .stream.advance(16)
        .rootVersion = try .stream.readLittleEndian!{u32}()
        let payloadLength = try .stream.readLittleEndian!{u64}()
        let checksum      = try .stream.readLittleEndian!{u32}()
        if payloadLength != input.count - Serialization.TagBin2.HeaderSize
        {
            fail SerializationError{"TagBin v2 payload length does not match the document"}
        }

        .rootEnd = input.count
        if Hash.crc32c(input[Serialization.TagBin2.HeaderSize to ]) != checksum
        {
            fail SerializationError{"TagBin v2 payload checksum does not match"}
        }

        if expected and try Serialization.validateTagBin2Schema(expected) != .rootTypeId
        {
            fail SerializationError{"TagBin v2 root type ID does not match the requested schema"}
        }

        .rootPending = true
    }

    #[Swag.NoDoc]
    mtd endRoot() fail
    {
        if .badValueEnd
        {
            fail SerializationError{"TagBin v2 value contains trailing bytes"}
        }

        if .stream.position() != .rootEnd
        {
            fail SerializationError{"TagBin v2 root payload contains trailing bytes"}
        }
    }

    #[Swag.NoDoc]
    mtd isTextual()->bool => false
    #[Swag.NoDoc]
    mtd version()->u32 => .records.isEmpty() ? .rootVersion : .records.back().version

    #[Swag.NoDoc]
    mtd beginStruct(type: const *Swag.TypeInfoStruct, data: [*]u8?)->bool fail
    {
        let plan = try .planFor(type)
        var record: TagBin2RecordFrame
        if .rootPending and .records.isEmpty()
        {
            .rootPending = false
            if plan.typeId != .rootTypeId
            {
                fail SerializationError{"TagBin v2 root type ID does not match the requested schema"}
            }

            record = try .openRecord(.rootTypeId, .rootVersion, .rootEnd, plan)
        }
        else
        {
            let value = try .currentValue()
            if value.kind != 11 or value.end - .stream.position() < 16
            {
                fail SerializationError{"TagBin v2 struct value is not a record"}
            }

            var typeId: Guid128
            Memory.copy(&typeId.bytes, .stream.remainingBytes().buffer, 16)
            .stream.advance(16)
            let version = try .readBoundedVarint(value.end)
            if version > Swag.U32.Max or typeId != plan.typeId
            {
                fail SerializationError{"TagBin v2 record type ID does not match the requested schema"}
            }

            record = try .openRecord(typeId, cast(u32, version), value.end, plan)
        }

        let source = unwrap .input
        var sidecar: *Array!{Serialization.UnknownField}?
        if plan.hasUnknownFields
        {
            sidecar        = cast(*Array!{Serialization.UnknownField}, unwrap data + plan.unknownFieldsOffset)
            record.sidecar = sidecar
            var oldIndex = 0_u64
            while oldIndex < sidecar.count
            {
                if not sidecar[oldIndex].ownsStringView
                {
                    sidecar.removeAtOrdered(oldIndex)
                    continue
                }

                oldIndex += 1
            }
        }

        if not record.streaming
        {
            for index in record.rangeCount
            {
                let field = .fieldRanges[record.rangeStart + index]
                if plan.fieldById(field.id)
                {
                    continue
                }

                let raw     = source[field.start until field.end]
                var unknown = try Serialization.TagBin2.decodeValueBytesWithSharedBudget(raw, &.valueNodes, &.allocationBytes, .records.count)
                if sidecar
                {
                    try .chargeAllocation(#typeof(Serialization.UnknownField).sizeof)
                    var entry = Serialization.UnknownField{id: field.id, value: #move unknown}
                    sidecar.add(#move entry)
                }
            }
        }

        .records.add(#move record)
        return false
    }

    #[Swag.NoDoc]
    mtd endStruct() fail
    {
        if not .records.isEmpty()
        {
            let record = .records.popBack()
            .stream.setPosition(record.end)
            .fieldRanges.count = record.rangeStart
            .fieldNodeCount    -= record.fieldCount
        }
    }

    #[Swag.NoDoc]
    mtd currentPlan()->const *Serialization.TagBin2Plan fail
    {
        if .records.isEmpty() or not .records.back().plan
        {
            fail SerializationError{"TagBin v2 record plan is missing"}
        }

        return unwrap .records.back().plan
    }

    #[Swag.NoDoc]
    mtd beginElement(value: Swag.TypeValue)->bool fail
    {
        let idValue = Reflection.attributeValue(value, Serialization.TagBinFieldId, "value")
        if idValue == null
        {
            fail SerializationError{"TagBin v2 field needs Serialization.TagBinFieldId"}
        }

        return try .beginElementId(assume cast(u32, idValue))
    }

    #[Swag.NoDoc]
    mtd beginElementId(id: u32)->bool fail
    {
        if not id
        {
            fail SerializationError{"TagBin v2 field ID cannot be zero"}
        }

        if .records.isEmpty()
        {
            fail SerializationError{"TagBin v2 record context is missing"}
        }

        let record = .records.backPtr()
        if record.streaming
        {
            if record.hasRequestedId and id <= record.lastRequestedId
            {
                try .indexStreamingRecord(record)
            }
            else
            {
                record.lastRequestedId = id
                record.hasRequestedId  = true
            }
        }

        if record.streaming
        {
            let plan = unwrap record.plan
            while try .loadStreamingField(record)
            {
                let field = record.pendingField
                if field.id == id
                {
                    record.hasPendingField   = false
                    record.streamProcessedId = field.id
                    .stream.setPosition(field.start)
                    .selectedFields.add({id: id, end: field.end, found: true})
                    return true
                }

                if field.id > id
                {
                    break
                }

                if not plan.fieldById(field.id)
                {
                    try .discardUnknownField(record, field)
                }

                .stream.setPosition(field.end)
                record.streamProcessedId = field.id
                record.hasPendingField   = false
            }

            .selectedFields.add({id: id, end: 0, found: false})
            return false
        }

        let field = .findField(record, id)
        if not field
        {
            .selectedFields.add({id: id, end: 0, found: false})
            return false
        }

        .stream.setPosition(field.start)
        .selectedFields.add({id: id, end: field.end, found: true})
        return true
    }

    #[Swag.NoDoc]
    mtd endElement(_: Swag.TypeValue) fail
    {
        try .endElementId()
    }

    #[Swag.NoDoc]
    mtd endElementId() fail
    {
        if .selectedFields.isEmpty()
        {
            fail SerializationError{"TagBin v2 field context is missing"}
        }

        let selected = .selectedFields.popBack()
        if selected.found and .stream.position() != selected.end
        {
            fail SerializationError{"TagBin v2 field contains trailing value bytes"}
        }
    }

    #[Swag.NoDoc]
    mtd beginValue() fail
    {
        // The root record body is represented by a synthetic value frame. It is not a
        // nested value node, so allow one more active frame while preserving the wire depth.
        if .values.count > Serialization.TagBin2.MaxDepth
        {
            fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
        }

        if .rootPending and .values.isEmpty() and .records.isEmpty()
        {
            // Root records have no enclosing Value node on the wire.
            .values.add({kind: 11, end: .rootEnd,
                         packedCode: Serialization.TagBin2.PackedUnsupported,
                         packedCount: 0, packedIndex: 0, packedStart: 0,
                         packedElement: false})
            return
        }

        .valueNodes += 1
        if .valueNodes > Serialization.TagBin2.MaxNodes
        {
            fail SerializationError{"TagBin v2 node count exceeds the limit"}
        }

        if not .values.isEmpty() and .values.back().kind == Serialization.TagBin2.PackedArrayKind
        {
            let parent = .values.back()
            if parent.packedCode == Serialization.TagBin2.PackedUnsupported or not parent.packedIndex
            {
                fail SerializationError{"TagBin v2 packed element context is invalid"}
            }

            .values.add({kind: Serialization.TagBin2.PackedArrayKind, end: parent.end,
                         packedCode: parent.packedCode, packedCount: parent.packedCount,
                         packedIndex: parent.packedIndex - 1, packedStart: parent.packedStart,
                         packedElement: true})
            return
        }

        let end = .activeLimit()
        if .stream.position() >= end
        {
            fail SerializationError{"TagBin v2 value is truncated"}
        }

        let kind   = .stream.readU8()
        let length = try .readBoundedVarint(end)
        if length > Serialization.TagBin2.MaxValueBytes or length > end - .stream.position()
        {
            fail SerializationError{"TagBin v2 value length is invalid"}
        }

        .values.add({kind: kind, end: .stream.position() + length,
                     packedCode: Serialization.TagBin2.PackedUnsupported,
                     packedCount: 0, packedIndex: 0, packedStart: 0,
                     packedElement: false})
    }

    #[Swag.NoDoc]
    mtd endValue() fail
    {
        if .values.isEmpty()
        {
            .badValueEnd = true
            return
        }

        let frame = .values.popBack()
        if frame.packedElement
        {
            return
        }

        if .stream.position() != frame.end
        {
            .badValueEnd = true
            .stream.setPosition(frame.end)
        }
    }

    #[Swag.NoDoc]
    mtd readBorrowedString(destination: [*]u8, nullable: bool = false) fail
    {
        if .records.isEmpty() or .selectedFields.isEmpty()
        {
            fail SerializationError{"TagBin v2 borrowed string has no field context"}
        }

        let frame = try .currentValue()
        if frame.kind == 0
        {
            if not nullable or frame.end != .stream.position()
            {
                fail SerializationError{"TagBin v2 null is not valid for this borrowed string field"}
            }

            cast(*(string?), destination)[] = null
            let record = .records.backPtr()
            if record.sidecar
            {
                let sidecar = record.sidecar
                let fieldId = .selectedFields.back().id
                var index   = 0_u64
                while index < sidecar.count
                {
                    let oldOwner = sidecar.opIndexPtr(index)
                    if oldOwner.id == fieldId and oldOwner.ownsStringView
                    {
                        sidecar.removeAtOrdered(index)
                        continue
                    }

                    index += 1
                }
            }

            return
        }

        if frame.kind != 7
        {
            fail SerializationError{"TagBin v2 borrowed string has a non-text value"}
        }

        let count = frame.end - .stream.position()
        if count > Serialization.TagBin2.MaxStringBytes
        {
            fail SerializationError{"TagBin v2 text exceeds the string limit"}
        }

        let bytes = .stream.remainingBytes()[until count]
        if not Utf8.isValid(bytes)
        {
            fail SerializationError{"TagBin v2 text is invalid UTF-8"}
        }

        let record = .records.backPtr()
        if not record.sidecar
        {
            fail SerializationError{"TagBin v2 borrowed string needs a TagBinUnknownFields sidecar"}
        }

        let sidecar = record.sidecar
        let fieldId = .selectedFields.back().id
        try .chargeAllocation(count)
        var owner = String.from(cast(string, bytes))

        // Force heap backing so the view stays valid when the sidecar array moves. The entry is
        // moved in: adding a temporary copies it, and the copy shrinks the owner back to inline
        // storage that moves with the array.
        owner.reserve(Math.max(owner.count + 1, 17))
        try .chargeAllocation(#typeof(Serialization.UnknownField).sizeof)
        var entry = Serialization.UnknownField{id: fieldId, value: Serialization.Value.nullValue(),
                                               ownsStringView: true, stringOwner: #move owner}
        sidecar.add(#move entry)
        cast(*string, destination)[] = sidecar.backPtr().stringOwner.toString()
        var newOwnerIndex = sidecar.count - 1
        var ownerIndex    = 0_u64
        while ownerIndex < newOwnerIndex
        {
            let oldOwner = sidecar.opIndexPtr(ownerIndex)
            if oldOwner.id == fieldId and oldOwner.ownsStringView
            {
                sidecar.removeAtOrdered(ownerIndex)
                newOwnerIndex -= 1
            }
            else
            {
                ownerIndex += 1
            }
        }

        .stream.advance(count)
    }

    #[Swag.NoDoc]
    mtd beginSequence(typeElem: typeinfo?, data: *u8?, countElem: *u64)->bool fail
    {
        let frame = try .currentValue()
        if not typeElem
        {
            fail SerializationError{"TagBin v2 sequence is missing an element type"}
        }

        let type                = Reflection.resolveAliases(typeElem)
        let dynamicElement      = Reflection.dynamicArrayElementType(type)
        let declaredElementType = dynamicElement ? dynamicElement : type
        let isEnum              = Reflection.isEnum(declaredElementType)
        let elementType         = Reflection.enumUnderlyingType(declaredElementType)
        if Reflection.isString(declaredElementType) and not isEnum
        {
            fail UnsupportedFormatError{"TagBin v2 borrowed string arrays are unsupported; use Array!{Core.String}"}
        }

        if frame.kind == Serialization.TagBin2.PackedArrayKind
        {
            let subtype = .stream.readU8()
            let count   = try .readBoundedVarint(frame.end)
            if not count or count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 packed array count is invalid"}
            }

            var expected = Serialization.TagBin2.PackedUnsupported
            if elementType == #typeof(bool)
            {
                expected = Serialization.TagBin2.PackedBool
            }
            else if elementType == #typeof(s8) or
                    elementType == #typeof(s16) or
                    elementType == #typeof(s32) or
                    elementType == #typeof(s64)
            {
                expected = Serialization.TagBin2.PackedSigned
            }
            else if elementType == #typeof(u16) or
                    elementType == #typeof(u32) or
                    elementType == #typeof(u64) or
                    elementType == #typeof(rune) or
                    (isEnum and elementType == #typeof(u8))
            {
                expected = Serialization.TagBin2.PackedUnsigned
            }
            else if elementType == #typeof(f32)
            {
                expected = Serialization.TagBin2.PackedFloat32
            }
            else if elementType == #typeof(f64)
            {
                expected = Serialization.TagBin2.PackedFloat64
            }
            else if elementType == #typeof(String)
            {
                expected = Serialization.TagBin2.PackedText
            }

            if subtype != expected or subtype == Serialization.TagBin2.PackedUnsupported
            {
                fail SerializationError{"TagBin v2 packed array subtype does not match the schema"}
            }

            if not dynamicElement and count != countElem[]
            {
                fail SerializationError{"TagBin v2 static packed array count does not match its schema"}
            }

            if .valueNodes > Serialization.TagBin2.MaxNodes or
               count > Serialization.TagBin2.MaxNodes - .valueNodes
            {
                fail SerializationError{"TagBin v2 node count exceeds the limit"}
            }

            let packedStart = .stream.position()
            let remaining   = frame.end - packedStart
            if subtype == Serialization.TagBin2.PackedBool
            {
                let byteCount = count / 8 + (count % 8 ? 1 : 0)
                if remaining != byteCount
                {
                    fail SerializationError{"TagBin v2 packed boolean array length is invalid"}
                }

                if count % 8
                {
                    .stream.setPosition(frame.end - 1)
                    let lastByte = .stream.readU8()
                    .stream.setPosition(packedStart)
                    let validBits = cast(u8, (1_u32 << cast(u32, count % 8)) - 1)
                    if lastByte & (0xFF_u8 ^ validBits)
                    {
                        fail SerializationError{"TagBin v2 packed boolean padding bits are nonzero"}
                    }
                }
            }
            else if subtype == Serialization.TagBin2.PackedFloat32 and
                    (count > remaining / 4 or count * 4 != remaining)
            {
                fail SerializationError{"TagBin v2 packed binary32 array length is invalid"}
            }
            else if subtype == Serialization.TagBin2.PackedFloat64 and
                    (count > remaining / 8 or count * 8 != remaining)
            {
                fail SerializationError{"TagBin v2 packed binary64 array length is invalid"}
            }

            let packedFrame = .values.backPtr()
            packedFrame.packedCode  = subtype
            packedFrame.packedCount = count
            packedFrame.packedIndex = 0
            packedFrame.packedStart = packedStart
            .sequenceCounts.add(0)
            countElem[] = count
            if dynamicElement
            {
                try .chargeElements(count, elementType.sizeof)
            }

            // Decode the dominant s32 packed array in one backend call. This keeps the
            // same canonical varint/range checks while avoiding reflected dispatch and
            // per-element frame pushes for every score.
            if subtype == Serialization.TagBin2.PackedSigned and
               not isEnum and
               elementType == #typeof(s32)
            {
                if .values.count > Serialization.TagBin2.MaxDepth
                {
                    fail SerializationError{"TagBin v2 nesting depth exceeds the limit"}
                }

                if dynamicElement
                {
                    Reflection.clearDynamicArray(data, elementType)
                    Reflection.reserveDynamicArray(data, elementType, count)
                    let array     = assume cast(*Array!{u8}, data)
                    var values    = cast([*]s32, array.storage())
                    let remaining = .stream.remainingBytes()
                    let payload   = Swag.makeSlice(remaining.buffer, frame.end - .stream.position())
                    var cursor    = 0_u64
                    for count
                    {
                        let encoded = try .readPackedS32Varint(payload, &cursor)
                        values[] = cast(s32, encoded >> 1) ^ -cast(s32, encoded & 1)
                        values   += 1
                    }

                    .stream.advance(cursor)
                    array.count = count
                }
                else
                {
                    if not data
                    {
                        fail SerializationError{"TagBin v2 static array destination is null"}
                    }

                    var values    = cast([*]s32, data)
                    let remaining = .stream.remainingBytes()
                    let payload   = Swag.makeSlice(remaining.buffer, frame.end - .stream.position())
                    var cursor    = 0_u64
                    for count
                    {
                        let encoded = try .readPackedS32Varint(payload, &cursor)
                        values[] = cast(s32, encoded >> 1) ^ -cast(s32, encoded & 1)
                        values   += 1
                    }

                    .stream.advance(cursor)
                }

                if .stream.position() != frame.end
                {
                    fail SerializationError{"TagBin v2 packed array payload contains trailing bytes"}
                }

                .valueNodes += count
                .values.backPtr().packedIndex = count
                return true
            }

            return false
        }

        if frame.kind == 8 and not isEnum and declaredElementType == #typeof(u8)
        {
            let count = frame.end - .stream.position()
            if count > Serialization.TagBin2.MaxValueBytes
            {
                fail SerializationError{"TagBin v2 byte value exceeds the value limit"}
            }

            if dynamicElement
            {
                try .chargeElements(count, elementType.sizeof)
                Reflection.reserveDynamicArray(data, elementType, count)
                let array = assume cast(*Array!{u8}, data)
                if count
                {
                    Memory.copy(array.storage(), .stream.remainingBytes().buffer, count)
                }

                array.count = count
                countElem[] = count
            }
            else
            {
                if count != countElem[]
                {
                    fail SerializationError{"TagBin v2 static byte array length does not match its schema"}
                }

                let retained = Math.min(countElem[], count)
                if retained
                {
                    Memory.copy(unwrap data, .stream.remainingBytes().buffer, retained)
                }

                countElem[] = retained
            }

            .stream.setPosition(frame.end)
            return true
        }

        if frame.kind != 9
        {
            fail SerializationError{"TagBin v2 sequence value has an unsupported kind"}
        }

        let count = try .readBoundedVarint(frame.end)
        if count > Serialization.TagBin2.MaxItems
        {
            fail SerializationError{"TagBin v2 array count exceeds the item limit"}
        }

        if not dynamicElement and count != countElem[]
        {
            fail SerializationError{"TagBin v2 static array count does not match its schema"}
        }

        if dynamicElement
        {
            try .chargeElements(count, elementType.sizeof)
        }

        .sequenceCounts.add(0)
        countElem[] = count
        return false
    }

    #[Swag.NoDoc]
    mtd endSequence() fail
    {
        if .sequenceCounts.isEmpty()
        {
            return
        }

        let skipped = .sequenceCounts.popBack()
        if not .values.isEmpty() and .values.back().kind == Serialization.TagBin2.PackedArrayKind
        {
            let packed = .values.back()
            if packed.packedIndex != packed.packedCount
            {
                fail SerializationError{"TagBin v2 packed array element count was not consumed"}
            }

            if packed.packedCode != Serialization.TagBin2.PackedBool and .stream.position() != packed.end
            {
                fail SerializationError{"TagBin v2 packed array payload contains trailing bytes"}
            }

            .stream.setPosition(packed.end)
            return
        }

        if skipped
        {
            // Static arrays may have fewer slots than the stream. Skip each excess value by
            // its self-delimiting header without allocating or materializing it.
            for skipped
            {
                let end = .activeLimit()
                if .stream.position() >= end
                {
                    fail SerializationError{"TagBin v2 array is truncated"}
                }

                .stream.advance(1)
                let length = try .readBoundedVarint(end)
                if length > end - .stream.position()
                {
                    fail SerializationError{"TagBin v2 array element is truncated"}
                }

                .stream.advance(length)
            }
        }
    }

    #[Swag.NoDoc]
    mtd toNextSequenceElement(count: *u64)->bool
    {
        if not count[]
        {
            return false
        }

        if not .values.isEmpty() and .values.back().kind == Serialization.TagBin2.PackedArrayKind
        {
            let packed = .values.backPtr()
            if packed.packedIndex >= packed.packedCount
            {
                .badValueEnd = true
                return false
            }

            packed.packedIndex += 1
        }

        count[] -= 1
        return true
    }

    #[Swag.NoDoc]
    mtd beginSection(_: Serialization.SectionKind) fail
    {
        fail UnsupportedFormatError{"TagBin v2 custom sections are not implemented"}
    }

    #[Swag.NoDoc]
    mtd endSection() fail {}

    #[Swag.NoDoc]
    mtd chargeReadAllocation(requestedBytes: u64) fail
    {
        try .chargeAllocation(requestedBytes)
    }

    #[Swag.NoDoc]
    mtd(NT) readNative()->NT fail
    {
        let frame = try .currentValue()
        if frame.kind == 0
        {
            if frame.end != .stream.position()
            {
                fail SerializationError{"TagBin v2 null payload must be empty"}
            }

            #static if NT == Core.String
            {
                return String{}
            }
            else
            {
                fail SerializationError{"TagBin v2 null is not valid for this native type"}
            }
        }

        #static if NT == Core.String
        {
            if frame.kind == Serialization.TagBin2.PackedArrayKind
            {
                if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedText
                {
                    fail SerializationError{"TagBin v2 packed text element has the wrong subtype"}
                }

                let count = try .readBoundedVarint(frame.end)
                if count > Serialization.TagBin2.MaxStringBytes or count > frame.end - .stream.position()
                {
                    fail SerializationError{"TagBin v2 packed text length is invalid"}
                }

                let bytes = .stream.remainingBytes()[until count]
                if not Utf8.isValid(bytes)
                {
                    fail SerializationError{"TagBin v2 packed text is invalid UTF-8"}
                }

                var result: String
                try .chargeAllocation(count)
                result = String.from(cast(string, bytes))
                .stream.advance(count)
                return result
            }

            if frame.kind != 7
            {
                fail SerializationError{"TagBin v2 text has the wrong kind"}
            }

            let count = frame.end - .stream.position()
            if count > Serialization.TagBin2.MaxStringBytes
            {
                fail SerializationError{"TagBin v2 text exceeds the string limit"}
            }

            let bytes = .stream.remainingBytes()[until count]
            if not Utf8.isValid(bytes)
            {
                fail SerializationError{"TagBin v2 text is invalid UTF-8"}
            }

            var result: String
            try .chargeAllocation(count)
            result = String.from(cast(string, bytes))
            .stream.advance(count)
            return result
        }
        else
        {
            #static switch NT
            {
            case bool:
                if frame.kind == Serialization.TagBin2.PackedArrayKind
                {
                    if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedBool
                    {
                        fail SerializationError{"TagBin v2 packed boolean element has the wrong subtype"}
                    }

                    .stream.setPosition(frame.packedStart + frame.packedIndex / 8)
                    let packedByte = .stream.readU8()
                    let mask       = cast(u8, 1_u32 << cast(u32, frame.packedIndex % 8))
                    return (packedByte & mask) != 0
                }

                if (frame.kind != 1 and frame.kind != 2) or frame.end != .stream.position()
                {
                    fail SerializationError{"TagBin v2 boolean payload is invalid"}
                }

                return frame.kind == 2

            case s8, s16, s32, s64:
                let packed = frame.kind == Serialization.TagBin2.PackedArrayKind
                if packed
                {
                    if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedSigned
                    {
                        fail SerializationError{"TagBin v2 packed signed element has the wrong subtype"}
                    }
                }
                else if frame.kind != 3
                {
                    fail SerializationError{"TagBin v2 signed value has the wrong kind"}
                }

                let encoded = try .readBoundedVarint(frame.end)
                let decoded = cast(s64, encoded >> 1) ^ -cast(s64, encoded & 1)
                if not packed and .stream.position() != frame.end
                {
                    fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
                }

                #static if NT == s8
                {
                    if decoded < Swag.S8.Min or decoded > Swag.S8.Max
                    {
                        fail SerializationError{"TagBin v2 signed value does not fit s8"}
                    }
                }

                #static if NT == s16
                {
                    if decoded < Swag.S16.Min or decoded > Swag.S16.Max
                    {
                        fail SerializationError{"TagBin v2 signed value does not fit s16"}
                    }
                }

                #static if NT == s32
                {
                    if decoded < Swag.S32.Min or decoded > Swag.S32.Max
                    {
                        fail SerializationError{"TagBin v2 signed value does not fit s32"}
                    }
                }

                return cast(NT, decoded)

            case u8, u16, u32, u64, rune:
                let packed = frame.kind == Serialization.TagBin2.PackedArrayKind
                if packed
                {
                    if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedUnsigned
                    {
                        fail SerializationError{"TagBin v2 packed unsigned element has the wrong subtype"}
                    }
                }
                else if frame.kind != 4
                {
                    fail SerializationError{"TagBin v2 unsigned value has the wrong kind"}
                }

                let decoded = try .readBoundedVarint(frame.end)
                if not packed and .stream.position() != frame.end
                {
                    fail SerializationError{"TagBin v2 integer payload has trailing bytes"}
                }

                #static if NT == u8
                {
                    if decoded > Swag.U8.Max
                    {
                        fail SerializationError{"TagBin v2 unsigned value does not fit u8"}
                    }
                }

                #static if NT == u16
                {
                    if decoded > Swag.U16.Max
                    {
                        fail SerializationError{"TagBin v2 unsigned value does not fit u16"}
                    }
                }

                #static if NT == u32
                {
                    if decoded > Swag.U32.Max
                    {
                        fail SerializationError{"TagBin v2 unsigned value does not fit u32"}
                    }
                }

                #static if NT == rune
                {
                    if decoded > 0x10FFFF or (decoded >= 0xD800 and decoded <= 0xDFFF)
                    {
                        fail SerializationError{"TagBin v2 unsigned value is not a Unicode scalar"}
                    }
                }

                return cast(NT, decoded)

            case f32:
                if frame.kind == Serialization.TagBin2.PackedArrayKind
                {
                    if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedFloat32
                    {
                        fail SerializationError{"TagBin v2 packed binary32 element has the wrong subtype"}
                    }
                }
                else if frame.kind != 5 or frame.end - .stream.position() != 4
                {
                    fail SerializationError{"TagBin v2 binary32 payload must contain four bytes"}
                }

                return cast #bit (f32, try .stream.readLittleEndian!{u32}())

            case f64:
                if frame.kind == Serialization.TagBin2.PackedArrayKind
                {
                    if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedFloat64
                    {
                        fail SerializationError{"TagBin v2 packed binary64 element has the wrong subtype"}
                    }
                }
                else if frame.kind != 6 or frame.end - .stream.position() != 8
                {
                    fail SerializationError{"TagBin v2 binary64 payload must contain eight bytes"}
                }

                return cast #bit (f64, try .stream.readLittleEndian!{u64}())

            case string:
                if frame.kind == Serialization.TagBin2.PackedArrayKind
                {
                    if not frame.packedElement or frame.packedCode != Serialization.TagBin2.PackedText
                    {
                        fail SerializationError{"TagBin v2 packed text element has the wrong subtype"}
                    }

                    let count = try .readBoundedVarint(frame.end)
                    if count > Serialization.TagBin2.MaxStringBytes or count > frame.end - .stream.position()
                    {
                        fail SerializationError{"TagBin v2 packed text length is invalid"}
                    }

                    let bytes = .stream.remainingBytes()[until count]
                    if not Utf8.isValid(bytes)
                    {
                        fail SerializationError{"TagBin v2 packed text is invalid UTF-8"}
                    }

                    var result: String
                    try .chargeAllocation(count)
                    result = String.from(cast(string, bytes))
                    .stream.advance(count)
                    return result
                }

                if frame.kind != 7
                {
                    fail SerializationError{"TagBin v2 text has the wrong kind"}
                }

                let count = frame.end - .stream.position()
                if count > Serialization.TagBin2.MaxStringBytes
                {
                    fail SerializationError{"TagBin v2 text exceeds the string limit"}
                }

                let bytes = .stream.remainingBytes()[until count]
                if not Utf8.isValid(bytes)
                {
                    fail SerializationError{"TagBin v2 text is invalid UTF-8"}
                }

                var result: String
                try .chargeAllocation(count)
                result = String.from(cast(string, bytes))
                .stream.advance(count)
                return result

            default:
                fail SerializationError{"TagBin v2 native type is unsupported"}
            }
        }
    }

    #[Swag.NoDoc]
    mtd readBufferU8(count: u64)->*u8? fail
    {
        let frame = try .currentValue()
        if frame.kind != 8 or count != frame.end - .stream.position()
        {
            fail SerializationError{"TagBin v2 byte value has an invalid length"}
        }

        if not count
        {
            return null
        }

        try .chargeAllocation(count)
        let result = cast(*u8, Memory.alloc(count))
        Memory.copy(result, .stream.remainingBytes().buffer, count)
        .stream.advance(count)
        return result
    }

    #[Swag.NoDoc]
    mtd readBool()->bool fail => try .readNative!{bool}()
    #[Swag.NoDoc]
    mtd readS8()->s8 fail => try .readNative!{s8}()
    #[Swag.NoDoc]
    mtd readS16()->s16 fail => try .readNative!{s16}()
    #[Swag.NoDoc]
    mtd readS32()->s32 fail => try .readNative!{s32}()
    #[Swag.NoDoc]
    mtd readS64()->s64 fail => try .readNative!{s64}()
    #[Swag.NoDoc]
    mtd readU8()->u8 fail => try .readNative!{u8}()
    #[Swag.NoDoc]
    mtd readU16()->u16 fail => try .readNative!{u16}()
    #[Swag.NoDoc]
    mtd readU32()->u32 fail => try .readNative!{u32}()
    #[Swag.NoDoc]
    mtd readU64()->u64 fail => try .readNative!{u64}()
    #[Swag.NoDoc]
    mtd readF32()->f32 fail => try .readNative!{f32}()
    #[Swag.NoDoc]
    mtd readF64()->f64 fail => try .readNative!{f64}()
    #[Swag.NoDoc]
    mtd readString()->String fail => try .readNative!{String}()
}
