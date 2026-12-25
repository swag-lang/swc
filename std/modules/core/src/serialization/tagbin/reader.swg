#global namespace Serialization
#global namespace Read
#global public

using Swag, Core.Errors

#[Swag.NoDoc]
public struct TagBinFieldRange
{
    id:    u32
    start: u64
    end:   u64
}

#[Swag.NoDoc]
public struct TagBinValueFrame
{
    kind:          u8
    end:           u64
    packedCode:    u8 = Serialization.TagBin.PackedUnsupported
    packedCount:   u64
    packedIndex:   u64
    packedStart:   u64
    packedElement: bool
}

#[Swag.NoDoc]
public struct TagBinSelectedField
{
    id:    u32
    end:   u64
    found: bool
}

#[Swag.NoDoc]
public struct TagBinRecordFrame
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
    pendingField:      TagBinFieldRange
    hasRequestedId:    bool
    hasPendingField:   bool
    streaming:         bool
    plan:              maybe *const Serialization.TagBinPlan
    sidecar:           maybe *Array!{Serialization.UnknownField}
}

// Direct cursor reader for TagBin. Record indexes contain only field byte ranges; values
// remain in the borrowed document and are decoded directly into the destination.
#[Swag.Opaque]
// Reads TagBin records directly into reflected structs from a borrowed document slice.
struct TagBin
{
    private
    {
        input:           maybe [..] const u8
        stream:          ByteStream
        expectedRoot:    maybe *const Swag.TypeInfoStruct
        cachedPlanType:  maybe *const Swag.TypeInfoStruct
        cachedPlan:      maybe *const Serialization.TagBinPlan
        rootTypeId:      Guid128
        rootVersion:     u32
        rootEnd:         u64
        rootPending:     bool
        values:          Array!{TagBinValueFrame}
        records:         Array!{TagBinRecordFrame}
        fieldRanges:     Array!{TagBinFieldRange}
        selectedFields:  Array!{TagBinSelectedField}
        fieldNodeCount:  u64
        valueNodes:      u64
        allocationBytes: u64
        badValueEnd:     bool
    }
}

impl TagBin
{
    private mtd planFor(type: *const Swag.TypeInfoStruct)->*const Serialization.TagBinPlan fail
    {
        if .cachedPlanType == type and .cachedPlan
        {
            return .cachedPlan
        }

        let plan = try Serialization.tagBinPlanFor(type)
        .cachedPlanType = type
        .cachedPlan     = plan
        return plan
    }

    #[Swag.NoDoc]
    public mtd chargeAllocation(requestedBytes: u64) fail
    {
        try Serialization.TagBin.chargeDecodedAllocationBudget(ref .allocationBytes, requestedBytes)
    }

    #[Swag.NoDoc]
    public mtd chargeElements(count, elementSize: u64) fail
    {
        if elementSize and count > Swag.U64.Max / elementSize
        {
            fail SerializationError{"TagBin decoded allocation budget exceeded"}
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
        // A packed header reads its subtype before its count, so an empty payload leaves the stream past `end`.
        let position = .stream.position()
        if position > end
        {
            fail SerializationError{"TagBin varint is truncated"}
        }

        let bytes  = .stream.remainingBytes()
        var cursor = 0_u64
        let value  = try Serialization.TagBin.readVarint(bytes[until end - position], ref cursor)
        .stream.advance(cursor)
        return value
    }

    // Reads the ID and the length that precede a record field and returns its byte range. IDs grow
    // from one field to the next. The stream stays at the start of the field.
    private mtd readFieldRange(end, previousId: u64)->TagBinFieldRange fail
    {
        let id     = try .readBoundedVarint(end)
        let length = try .readBoundedVarint(end)
        let start  = .stream.position()
        if not id or
           id > Swag.U32.Max or
           id <= previousId or
           length > Serialization.TagBin.MaxValueBytes or
           length > end - start
        {
            fail SerializationError{"TagBin record field framing is invalid"}
        }

        return {id: cast(u32, id), start: start, end: start + length}
    }

    private mtd findField(record: *TagBinRecordFrame, id: u32)->maybe *const TagBinFieldRange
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

    private mtd openRecord(typeId: Guid128, version: u32, end: u64, plan: *const Serialization.TagBinPlan)->TagBinRecordFrame fail
    {
        let count = try .readBoundedVarint(end)

        // A field needs at least four bytes: a one-byte ID, one-byte frame length,
        // and a minimum two-byte encoded value (kind plus its payload length).
        if count > Serialization.TagBin.MaxItems or count > (end - .stream.position()) / 4
        {
            fail SerializationError{Errors.mkString(Format.toString("TagBin record count/framing invalid: count [[%]], position [[%]], end [[%]]",
                                                                    count,
                                                                    .stream.position(),
                                                                    end))}
        }

        var record: TagBinRecordFrame
        record.typeId          = typeId
        record.version         = version
        record.end             = end
        record.rangeStart      = .fieldRanges.count
        record.rangeCount      = count
        record.fieldCount      = count
        record.fieldsStart     = .stream.position()
        record.streamRemaining = count
        record.streaming       = not plan.hasISerialize
        record.plan            = plan
        if .fieldNodeCount > Serialization.TagBin.MaxNodes or
           count > Serialization.TagBin.MaxNodes - .fieldNodeCount
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        .fieldNodeCount += count
        if record.streaming
        {
            return record
        }

        try .chargeElements(count, #typeof(TagBinFieldRange).sizeof)
        .fieldRanges.reserve(.fieldRanges.count + count)
        var previous = 0_u64
        for count
        {
            let field = try .readFieldRange(end, previous)
            previous = field.id
            .fieldRanges.add(field)
            .stream.setPosition(field.end)
        }

        if .stream.position() != end
        {
            fail SerializationError{"TagBin record payload contains trailing bytes"}
        }

        return record
    }

    private mtd loadStreamingField(record: *TagBinRecordFrame)->bool fail
    {
        if record.hasPendingField
        {
            return true
        }

        if not record.streamRemaining
        {
            return false
        }

        record.pendingField    = try .readFieldRange(record.end, record.streamPrevious)
        record.streamPrevious  = record.pendingField.id
        record.streamRemaining -= 1
        record.hasPendingField = true
        return true
    }

    private mtd discardUnknownField(record: *TagBinRecordFrame,
                                    field: TagBinFieldRange) fail
    {
        let source = unwrap .input
        let raw    = source[field.start until field.end]
        var value  = try Serialization.TagBin.decodeValueBytesWithSharedBudget(raw,
                                                                               ref .valueNodes,
                                                                               ref .allocationBytes,
                                                                               .records.count)
        if record.sidecar
        {
            try .chargeAllocation(#typeof(Serialization.UnknownField).sizeof)
            record.sidecar.add(Serialization.UnknownField{id: field.id, value: #move value})
        }
    }

    private mtd indexStreamingRecord(record: *TagBinRecordFrame) fail
    {
        let savedPosition = .stream.position()
        .stream.setPosition(record.fieldsStart)
        try .chargeElements(record.fieldCount, #typeof(TagBinFieldRange).sizeof)
        .fieldRanges.reserve(.fieldRanges.count + record.fieldCount)

        let plan     = unwrap record.plan
        var previous = 0_u64
        for record.fieldCount
        {
            let field = try .readFieldRange(record.end, previous)
            previous = field.id
            .fieldRanges.add(field)
            if field.id > record.streamProcessedId and not plan.fieldById(field.id)
            {
                try .discardUnknownField(record, field)
            }

            .stream.setPosition(field.end)
        }

        if .stream.position() != record.end
        {
            fail SerializationError{"TagBin record payload contains trailing bytes"}
        }

        .stream.setPosition(savedPosition)
        record.streaming   = false
        record.rangeCount  = record.fieldCount
        record.fieldCursor = 0
    }

    #[Swag.NoDoc]
    mtd finishStruct() fail
        where ends any Array!{UnknownField}.buffer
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
            fail SerializationError{"TagBin record payload contains trailing bytes"}
        }
    }

    // Exposes the current frame to the generic native reader implementation.
    #[Swag.NoDoc]
    mtd currentValue()->TagBinValueFrame fail
    {
        if .values.isEmpty()
        {
            fail SerializationError{"TagBin value context is missing"}
        }

        return .values.back()
    }

    #[Swag.NoDoc]
    mtd setExpectedRootType(type: typeinfo) fail
        where .expectedRoot keeps type
    {
        if not Reflection.isStruct(type)
        {
            fail SerializationError{"TagBin root must be a struct"}
        }

        .expectedRoot = assume cast(*const Swag.TypeInfoStruct, type)
    }

    #[Swag.NoDoc]
    mtd startRead(input: [..] const u8) fail
        where .input keeps input
        where .stream keeps input
        where ends me
    {
        .input        = input
        .stream       = ByteStream.openRead(input)
        .expectedRoot = null
        .values.clear()
        .records.clear()
        .fieldRanges.clear()
        .selectedFields.clear()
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
        let header = try Serialization.TagBin.readDocumentHeader(unwrap .input)
        if expected and try Serialization.validateTagBinSchema(expected) != header.typeId
        {
            fail SerializationError{"TagBin root type ID does not match the requested schema"}
        }

        .rootTypeId  = header.typeId
        .rootVersion = header.version
        .rootEnd     = .stream.length()
        .rootPending = true
        .stream.setPosition(Serialization.TagBin.HeaderSize)
    }

    #[Swag.NoDoc]
    mtd endRoot() fail
    {
        if .badValueEnd
        {
            fail SerializationError{"TagBin value contains trailing bytes"}
        }

        if .stream.position() != .rootEnd
        {
            fail SerializationError{"TagBin root payload contains trailing bytes"}
        }
    }

    #[Swag.NoDoc]
    mtd isTextual()->bool => false
    #[Swag.NoDoc]
    mtd version()->u32 => .records.isEmpty() ? .rootVersion : .records.back().version

    #[Swag.NoDoc]
    mtd beginStruct(type: *const Swag.TypeInfoStruct, data: maybe [*]u8)->bool fail
        where .cachedPlanType keeps type
        where .records keeps data
        where ends .fieldRanges
        where ends .records
        where ends data
    {
        let plan = try .planFor(type)
        var record: TagBinRecordFrame
        if .rootPending and .records.isEmpty()
        {
            .rootPending = false
            if plan.typeId != .rootTypeId
            {
                fail SerializationError{"TagBin root type ID does not match the requested schema"}
            }

            record = try .openRecord(.rootTypeId, .rootVersion, .rootEnd, plan)
        }
        else
        {
            let value = try .currentValue()
            if value.kind != 11 or value.end - .stream.position() < 16
            {
                fail SerializationError{"TagBin struct value is not a record"}
            }

            let typeId = Serialization.TagBin.readTypeId(.stream.remainingBytes())
            .stream.advance(16)
            let version = try .readBoundedVarint(value.end)
            if version > Swag.U32.Max or typeId != plan.typeId
            {
                fail SerializationError{"TagBin record type ID does not match the requested schema"}
            }

            record = try .openRecord(typeId, cast(u32, version), value.end, plan)
        }

        if plan.hasUnknownFields
        {
            record.sidecar = cast(*Array!{Serialization.UnknownField}, unwrap data + plan.unknownFieldsOffset)
            Serialization.TagBin.dropUnknownFields(record.sidecar)
        }

        if not record.streaming
        {
            let ranges = .fieldRanges.toSlice()[record.rangeStart until record.rangeStart + record.rangeCount]
            for range in ranges where not plan.fieldById(range.id)
            {
                try .discardUnknownField(ref record, range)
            }
        }

        .records.add(#move record)
        return false
    }

    #[Swag.NoDoc]
    mtd endStruct() fail
        where ends .records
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
    mtd currentPlan()->*const Serialization.TagBinPlan fail
    {
        if .records.isEmpty() or not .records.back().plan
        {
            fail SerializationError{"TagBin record plan is missing"}
        }

        return unwrap .records.back().plan
    }

    #[Swag.NoDoc]
    mtd beginElement(value: Swag.TypeValue)->bool fail
        where ends .selectedFields
        where ends .fieldRanges
        where ends any Array!{UnknownField}.buffer
    {
        let idValue = Reflection.attributeValue(value, Serialization.TagBinFieldId, "value")
        if idValue == null
        {
            fail SerializationError{"TagBin field needs Serialization.TagBinFieldId"}
        }

        return try .beginElementId(assume cast(u32, idValue))
    }

    #[Swag.NoDoc]
    mtd beginElementId(id: u32)->bool fail
        where ends .selectedFields
        where ends .fieldRanges
        where ends any Array!{UnknownField}.buffer
    {
        if not id
        {
            fail SerializationError{"TagBin field ID cannot be zero"}
        }

        if .records.isEmpty()
        {
            fail SerializationError{"TagBin record context is missing"}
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
        where ends .selectedFields
    {
        try .endElementId()
    }

    #[Swag.NoDoc]
    mtd endElementId() fail
        where ends .selectedFields
    {
        if .selectedFields.isEmpty()
        {
            fail SerializationError{"TagBin field context is missing"}
        }

        let selected = .selectedFields.popBack()
        if selected.found and .stream.position() != selected.end
        {
            fail SerializationError{"TagBin field contains trailing value bytes"}
        }
    }

    #[Swag.NoDoc]
    mtd beginValue() fail
        where ends .values
    {
        // The root record body is represented by a synthetic value frame. It is not a
        // nested value node, so allow one more active frame while preserving the wire depth.
        if .values.count > Serialization.TagBin.MaxDepth
        {
            fail SerializationError{"TagBin nesting depth exceeds the limit"}
        }

        if .rootPending and .values.isEmpty() and .records.isEmpty()
        {
            // Root records have no enclosing Value node on the wire.
            .values.add({kind: 11, end: .rootEnd})
            return
        }

        .valueNodes += 1
        if .valueNodes > Serialization.TagBin.MaxNodes
        {
            fail SerializationError{"TagBin node count exceeds the limit"}
        }

        if not .values.isEmpty() and .values.back().kind == Serialization.TagBin.PackedArrayKind
        {
            let parent = .values.back()
            if parent.packedCode == Serialization.TagBin.PackedUnsupported or not parent.packedIndex
            {
                fail SerializationError{"TagBin packed element context is invalid"}
            }

            var element = parent
            element.packedIndex   -= 1
            element.packedElement = true
            .values.add(element)
            return
        }

        let end = .activeLimit()
        if .stream.position() >= end
        {
            fail SerializationError{"TagBin value is truncated"}
        }

        let kind   = .stream.readU8()
        let length = try .readBoundedVarint(end)
        if length > Serialization.TagBin.MaxValueBytes or length > end - .stream.position()
        {
            fail SerializationError{"TagBin value length is invalid"}
        }

        .values.add({kind: kind, end: .stream.position() + length})
    }

    #[Swag.NoDoc]
    mtd endValue() fail
        where ends .values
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
        where ends any Array!{UnknownField}
    {
        if .records.isEmpty() or .selectedFields.isEmpty()
        {
            fail SerializationError{"TagBin borrowed string has no field context"}
        }

        let frame = try .currentValue()
        if frame.kind == 0
        {
            if not nullable or frame.end != .stream.position()
            {
                fail SerializationError{"TagBin null is not valid for this borrowed string field"}
            }

            try Serialization.TagBin.storeBorrowedText(destination, .records.back().sidecar, .selectedFields.back().id, null)
            return
        }

        if frame.kind != 7
        {
            fail SerializationError{"TagBin borrowed string has a non-text value"}
        }

        let text = try .textBytes(frame)
        try .chargeAllocation(text.count)
        try .chargeAllocation(#typeof(Serialization.UnknownField).sizeof)
        try Serialization.TagBin.storeBorrowedText(destination, .records.back().sidecar, .selectedFields.back().id, text)
        .stream.advance(text.count)
    }

    // Returns the text of the current value, checked and still unread, after the length a packed
    // element starts with.
    private mtd textBytes(frame: TagBinValueFrame)->string fail
    {
        var count = frame.end - .stream.position()
        if frame.kind == Serialization.TagBin.PackedArrayKind
        {
            let length = try .readBoundedVarint(frame.end)
            if length > frame.end - .stream.position()
            {
                fail SerializationError{"TagBin packed text length is invalid"}
            }

            count = length
        }

        if count > Serialization.TagBin.MaxStringBytes
        {
            fail SerializationError{"TagBin text exceeds the string limit"}
        }

        let bytes = .stream.remainingBytes()[until count]
        if not Utf8.isValid(bytes)
        {
            fail SerializationError{"TagBin text is invalid UTF-8"}
        }

        return cast(string, bytes)
    }

    // Reads an owned text value.
    #[Swag.NoDoc]
    mtd readText()->String fail
    {
        let frame = try .currentValue()
        try .checkNative(frame, 7, Serialization.TagBin.PackedText)
        let text = try .textBytes(frame)
        try .chargeAllocation(text.count)
        let result = String.from(text)
        .stream.advance(text.count)
        return result
    }

    // Checks that a value has the kind `kind`, or that a packed element has the subtype `subtype`.
    #[Swag.NoDoc]
    mtd checkNative(frame: TagBinValueFrame, kind, subtype: u8) fail
    {
        if frame.kind == Serialization.TagBin.PackedArrayKind
        {
            if not frame.packedElement or frame.packedCode != subtype
            {
                fail SerializationError{"TagBin packed element has the wrong subtype"}
            }
        }
        else if frame.kind != kind
        {
            fail SerializationError{"TagBin value has the wrong kind"}
        }
    }

    // Reads the varint of an integer value, which fills its payload unless it is a packed element.
    #[Swag.NoDoc]
    mtd readInteger(kind, subtype: u8)->u64 fail
    {
        let frame = try .currentValue()
        try .checkNative(frame, kind, subtype)
        let code = try .readBoundedVarint(frame.end)
        if frame.kind == kind and .stream.position() != frame.end
        {
            fail SerializationError{"TagBin integer payload has trailing bytes"}
        }

        return code
    }

    #[Swag.NoDoc]
    mtd beginSequence(typeElem: maybe typeinfo, data: maybe *u8, countElem: *u64)->bool fail
    {
        let frame = try .currentValue()
        if not typeElem
        {
            fail SerializationError{"TagBin sequence is missing an element type"}
        }

        let type                = Reflection.resolveAliases(typeElem)
        let dynamicElement      = Reflection.dynamicArrayElementType(type)
        let declaredElementType = dynamicElement ? dynamicElement : type
        let isEnum              = Reflection.isEnum(declaredElementType)
        let elementType         = Reflection.enumUnderlyingType(declaredElementType)
        if Reflection.isString(declaredElementType) and not isEnum
        {
            fail UnsupportedFormatError{"TagBin borrowed string arrays are unsupported; use Array!{Core.String}"}
        }

        if frame.kind == Serialization.TagBin.PackedArrayKind
        {
            let subtype = .stream.readU8()
            let count   = try .readBoundedVarint(frame.end)
            if not count or count > Serialization.TagBin.MaxItems
            {
                fail SerializationError{"TagBin packed array count is invalid"}
            }

            let expected = Serialization.TagBin.packedSubtype(declaredElementType)
            if subtype != expected or subtype == Serialization.TagBin.PackedUnsupported
            {
                fail SerializationError{"TagBin packed array subtype does not match the schema"}
            }

            if not dynamicElement and count != deref countElem
            {
                fail SerializationError{"TagBin static packed array count does not match its schema"}
            }

            if .valueNodes > Serialization.TagBin.MaxNodes or
               count > Serialization.TagBin.MaxNodes - .valueNodes
            {
                fail SerializationError{"TagBin node count exceeds the limit"}
            }

            let payload = .stream.remainingBytes()[until frame.end - .stream.position()]
            if subtype == Serialization.TagBin.PackedBool
            {
                if payload.count != (count + 7) / 8
                {
                    fail SerializationError{"TagBin packed boolean array length is invalid"}
                }

                let usedBits = cast(u32, count % 8)
                if usedBits and payload[payload.count - 1] >> usedBits != 0
                {
                    fail SerializationError{"TagBin packed boolean padding bits are nonzero"}
                }
            }
            else if subtype == Serialization.TagBin.PackedFloat32 and count * 4 != payload.count
            {
                fail SerializationError{"TagBin packed binary32 array length is invalid"}
            }
            else if subtype == Serialization.TagBin.PackedFloat64 and count * 8 != payload.count
            {
                fail SerializationError{"TagBin packed binary64 array length is invalid"}
            }

            let packedFrame = .values.backPtr()
            packedFrame.packedCode  = subtype
            packedFrame.packedCount = count
            packedFrame.packedIndex = 0
            packedFrame.packedStart = .stream.position()
            deref countElem         = count
            if dynamicElement
            {
                try .chargeElements(count, elementType.sizeof)
            }

            // Decode the dominant s32 packed array in one backend call. This keeps the
            // same canonical varint/range checks while avoiding reflected dispatch and
            // per-element frame pushes for every score.
            if subtype == Serialization.TagBin.PackedSigned and
               not isEnum and
               elementType == #typeof(s32)
            {
                if .values.count > Serialization.TagBin.MaxDepth
                {
                    fail SerializationError{"TagBin nesting depth exceeds the limit"}
                }

                if not data
                {
                    fail SerializationError{"TagBin array destination is null"}
                }

                var values = cast([*] s32, data)
                if dynamicElement
                {
                    Reflection.clearDynamicArray(data, elementType)
                    Reflection.reserveDynamicArray(data, elementType, count)
                    values = cast([*] s32, cast(*Array!{u8}, data).storage())
                }

                var cursor: u64
                try Serialization.TagBin.readPackedS32(payload, ref cursor, values, count)
                if cursor != payload.count
                {
                    fail SerializationError{"TagBin packed array payload contains trailing bytes"}
                }

                if dynamicElement
                {
                    cast(*Array!{u8}, data).count = count
                }

                .stream.advance(cursor)
                .valueNodes += count
                .values.backPtr().packedIndex = count
                return true
            }

            return false
        }

        if frame.kind == 8 and not isEnum and declaredElementType == #typeof(u8)
        {
            let count = frame.end - .stream.position()
            if count > Serialization.TagBin.MaxValueBytes
            {
                fail SerializationError{"TagBin byte value exceeds the value limit"}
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

                array.count     = count
                deref countElem = count
            }
            else
            {
                if count != deref countElem
                {
                    fail SerializationError{"TagBin static byte array length does not match its schema"}
                }

                if count
                {
                    Memory.copy(unwrap data, .stream.remainingBytes().buffer, count)
                }
            }

            .stream.setPosition(frame.end)
            return true
        }

        if frame.kind != 9
        {
            fail SerializationError{"TagBin sequence value has an unsupported kind"}
        }

        let count = try .readBoundedVarint(frame.end)
        if count > Serialization.TagBin.MaxItems
        {
            fail SerializationError{"TagBin array count exceeds the item limit"}
        }

        if not dynamicElement and count != deref countElem
        {
            fail SerializationError{"TagBin static array count does not match its schema"}
        }

        if dynamicElement
        {
            try .chargeElements(count, elementType.sizeof)
        }

        deref countElem = count
        return false
    }

    #[Swag.NoDoc]
    mtd endSequence() fail
    {
        if .values.isEmpty() or .values.back().kind != Serialization.TagBin.PackedArrayKind
        {
            return
        }

        let packed = .values.back()
        if packed.packedIndex != packed.packedCount
        {
            fail SerializationError{"TagBin packed array element count was not consumed"}
        }

        if packed.packedCode != Serialization.TagBin.PackedBool and .stream.position() != packed.end
        {
            fail SerializationError{"TagBin packed array payload contains trailing bytes"}
        }

        .stream.setPosition(packed.end)
    }

    #[Swag.NoDoc]
    mtd toNextSequenceElement(count: *u64)->bool
    {
        if not deref count
        {
            return false
        }

        if not .values.isEmpty() and .values.back().kind == Serialization.TagBin.PackedArrayKind
        {
            let packed = .values.backPtr()
            if packed.packedIndex >= packed.packedCount
            {
                .badValueEnd = true
                return false
            }

            packed.packedIndex += 1
        }

        deref count -= 1
        return true
    }

    #[Swag.NoDoc]
    mtd beginSection(_: Serialization.SectionKind) fail
    {
        fail UnsupportedFormatError{"TagBin custom sections are not implemented"}
    }

    #[Swag.NoDoc]
    mtd endSection() fail {}

    #[Swag.NoDoc]
    mtd chargeReadAllocation(requestedBytes: u64) fail
    {
        try .chargeAllocation(requestedBytes)
    }

    #[Swag.NoDoc]
    mtd readNative!{NT}()->NT fail
    {
        let frame = try .currentValue()
        if frame.kind == 0
        {
            if frame.end != .stream.position()
            {
                fail SerializationError{"TagBin null payload must be empty"}
            }

            #static if NT == Core.String
            {
                return String{}
            }
            else
            {
                fail SerializationError{"TagBin null is not valid for this native type"}
            }
        }

        #static switch NT
        {
        case Core.String, string:
            return try .readText()

        case bool:
            if frame.kind == Serialization.TagBin.PackedArrayKind
            {
                try .checkNative(frame, frame.kind, Serialization.TagBin.PackedBool)
                .stream.setPosition(frame.packedStart + frame.packedIndex / 8)
                return (.stream.readU8() >> cast(u32, frame.packedIndex % 8)) & 1 != 0
            }

            if (frame.kind != 1 and frame.kind != 2) or frame.end != .stream.position()
            {
                fail SerializationError{"TagBin boolean payload is invalid"}
            }

            return frame.kind == 2

        case s8, s16, s32, s64:
            let code = try .readInteger(3, Serialization.TagBin.PackedSigned)
            return try Serialization.TagBin.narrow!{NT}(Serialization.TagBin.unzigzag(code))

        case u8, u16, u32, u64:
            let value = try .readInteger(4, Serialization.TagBin.PackedUnsigned)
            return try Serialization.TagBin.narrow!{NT}(value)

        case rune:
            let value  = try .readInteger(4, Serialization.TagBin.PackedUnsigned)
            let scalar = cast(rune, try Serialization.TagBin.narrow!{u32}(value))
            if not Utf8.isValidRune(scalar)
            {
                fail SerializationError{"TagBin unsigned value is not a Unicode scalar"}
            }

            return scalar

        case f32:
            try .checkNative(frame, 5, Serialization.TagBin.PackedFloat32)
            if frame.kind == 5 and frame.end - .stream.position() != 4
            {
                fail SerializationError{"TagBin binary32 payload must contain four bytes"}
            }

            return cast #bit (f32, try .stream.readLittleEndian!{u32}())

        case f64:
            try .checkNative(frame, 6, Serialization.TagBin.PackedFloat64)
            if frame.kind == 6 and frame.end - .stream.position() != 8
            {
                fail SerializationError{"TagBin binary64 payload must contain eight bytes"}
            }

            return cast #bit (f64, try .stream.readLittleEndian!{u64}())

        default:
            fail SerializationError{"TagBin native type is unsupported"}
        }
    }

    #[Swag.NoDoc]
    mtd readBufferU8(count: u64)->maybe *u8 fail
    {
        let frame = try .currentValue()
        if frame.kind != 8 or count != frame.end - .stream.position()
        {
            fail SerializationError{"TagBin byte value has an invalid length"}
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
