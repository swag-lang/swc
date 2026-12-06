#global namespace Serialization
#global namespace Write
#global public

using Swag, Core.Errors

#[Swag.NoDoc]
public struct TagBin2WriteFrame
{
    lengthOffset: u64
    payloadStart: u64
    field:        bool
    packedCode:   u8
    packedCount:  u64
    packedIndex:  u64
    packedStart:  u64
}

#[Swag.NoDoc]
public struct TagBin2WriteRecord
{
    sidecar:      maybe *const Array!{Serialization.UnknownField}
    unknownOrder: Array!{u64}
    nextUnknown:  u64
    unknownCount: u64
    isRoot:       bool
}

// Direct streaming writer for the TagBin v2 wire format. It writes typed values into a
// single owned byte buffer and backpatches lengths; it never constructs a Serialization.Value tree.
#[Swag.Opaque]
// Writes reflected structs directly to a canonical TagBin v2 document.
struct TagBin2
{
    private
    {
        output:         maybe *ConcatBuffer
        bytes:          Array!{u8}
        rootPlan:       maybe *const Serialization.TagBin2Plan
        cachedPlanType: maybe *const Swag.TypeInfoStruct
        cachedPlan:     maybe *const Serialization.TagBin2Plan
        rootPending:    bool
        writeError:     bool
        valueNodes:     u64
        activeDepth:    u64
        frames:         Array!{TagBin2WriteFrame}
        records:        Array!{TagBin2WriteRecord}
    }
}

impl TagBin2
{
    #[Swag.NoDoc]
    mtd planIfCached(type: *const Swag.TypeInfoStruct)->maybe *const Serialization.TagBin2Plan
    {
        if .cachedPlanType == type and .cachedPlan
        {
            return .cachedPlan
        }

        let plan = Serialization.tagBin2PlanIfCached(type)
        if plan
        {
            .cachedPlanType = type
            .cachedPlan     = plan
        }

        return plan
    }

    #[Swag.NoDoc]
    mtd planFor(type: *const Swag.TypeInfoStruct)->*const Serialization.TagBin2Plan fail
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

    private mtd appendVarint(value: u64)
    {
        if .writeError
        {
            return
        }

        var current = value
        while current >= 0x80
        {
            .appendByte(cast(u8, (current & 0x7F) | 0x80))
            current >>= 7
        }

        .appendByte(cast(u8, current))
    }

    private mtd varintWidth(value: u64)->u64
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

    private mtd appendByte(value: u8)
    {
        if .writeError or .bytes.count >= Serialization.TagBin2.MaxDocumentBytes
        {
            .writeError = true
            return
        }

        .bytes.add(value)
    }

    private mtd appendBytes(bytes: [..] const u8)
    {
        if .writeError or
           bytes.count > Serialization.TagBin2.MaxDocumentBytes or
           .bytes.count > Serialization.TagBin2.MaxDocumentBytes - bytes.count
        {
            .writeError = true
            return
        }

        .bytes.add(bytes)
    }

    private mtd appendFixed(value: u64, width: u64)
    {
        for index in width
        {
            .appendByte(cast(u8, (value >> (index * 8)) & 0xFF))
        }
    }

    private mtd reserveLength()->u64
    {
        let offset = .bytes.count
        if .writeError or offset > Serialization.TagBin2.MaxDocumentBytes - 10
        {
            .writeError = true
            return offset
        }

        for 10
        {
            .bytes.add(0)
        }

        return offset
    }

    private mtd patchLength(offset, payloadStart: u64)
    {
        if .writeError or offset > .bytes.count or payloadStart > .bytes.count
        {
            return
        }

        var encoded: [10]u8
        var width     = 0_u64
        var remaining = .bytes.count - payloadStart
        if remaining > Serialization.TagBin2.MaxValueBytes
        {
            .writeError = true
            return
        }

        while remaining >= 0x80
        {
            encoded[width] = cast(u8, (remaining & 0x7F) | 0x80)
            width          += 1
            remaining      >>= 7
        }

        encoded[width] = cast(u8, remaining)
        width += 1
        if width < 10
        {
            Memory.copyOverlapping(.bytes.storage() + offset + width,
                                   .bytes.storage() + payloadStart,
                                   .bytes.count - payloadStart)
            .bytes.count -= 10 - width
        }

        Memory.copy(.bytes.storage() + offset, ref encoded, width)
    }

    private mtd beginLengthFrame(kind: u8)
    {
        .appendByte(kind)
        let lengthOffset = .reserveLength()
        .frames.add({lengthOffset: lengthOffset, payloadStart: .bytes.count, field: false,
                     packedCode: Serialization.TagBin2.PackedUnsupported,
                     packedCount: 0, packedIndex: 0, packedStart: 0})
    }

    #[Swag.NoDoc]
    mtd writeSigned(value: s64)
    {
        var zigzag: u64
        if value >= 0
        {
            zigzag = cast(u64, value) * 2
        }
        else
        {
            zigzag = cast(u64, -(value + 1)) * 2 + 1
        }

        if not .frames.isEmpty() and .frames.back().packedCode == Serialization.TagBin2.PackedSigned
        {
            let frame = .frames.backPtr()
            if frame.packedIndex >= frame.packedCount
            {
                .writeError = true
                return
            }

            .appendVarint(zigzag)
            frame.packedIndex += 1
            return
        }

        if zigzag < 0x4000
        {
            .appendByte(3)
            if zigzag < 0x80
            {
                .appendByte(1)
                .appendByte(cast(u8, zigzag))
            }
            else
            {
                .appendByte(2)
                .appendByte(cast(u8, (zigzag & 0x7F) | 0x80))
                .appendByte(cast(u8, zigzag >> 7))
            }

            return
        }

        .appendByte(3)
        .appendVarint(.varintWidth(zigzag))
        .appendVarint(zigzag)
    }

    #[Swag.NoDoc]
    mtd writeUnsigned(value: u64)
    {
        if not .frames.isEmpty() and .frames.back().packedCode == Serialization.TagBin2.PackedUnsigned
        {
            let frame = .frames.backPtr()
            if frame.packedIndex >= frame.packedCount
            {
                .writeError = true
                return
            }

            .appendVarint(value)
            frame.packedIndex += 1
            return
        }

        if value < 0x4000
        {
            .appendByte(4)
            if value < 0x80
            {
                .appendByte(1)
                .appendByte(cast(u8, value))
            }
            else
            {
                .appendByte(2)
                .appendByte(cast(u8, (value & 0x7F) | 0x80))
                .appendByte(cast(u8, value >> 7))
            }

            return
        }

        .appendByte(4)
        .appendVarint(.varintWidth(value))
        .appendVarint(value)
    }

    #[Swag.NoDoc]
    mtd writeRune(value: rune)
    {
        let scalar = cast(u32, value)
        if scalar > 0x10FFFF or (scalar >= 0xD800 and scalar <= 0xDFFF)
        {
            .writeError = true
        }

        .writeU32(scalar)
    }

    #[Swag.NoDoc]
    mtd writeText(value: string)
    {
        let bytes = cast([..] const u8, value)
        if bytes.count > Serialization.TagBin2.MaxStringBytes or not Utf8.isValid(bytes)
        {
            .writeError = true
            return
        }

        if not .frames.isEmpty() and .frames.back().packedCode == Serialization.TagBin2.PackedText
        {
            let frame = .frames.backPtr()
            let added = .varintWidth(bytes.count) + bytes.count
            if frame.packedIndex >= frame.packedCount or
               added > Serialization.TagBin2.MaxValueBytes or
               frame.payloadStart > .bytes.count or
               .bytes.count - frame.payloadStart > Serialization.TagBin2.MaxValueBytes - added
            {
                .writeError = true
                return
            }

            .appendVarint(bytes.count)
            .appendBytes(bytes)
            frame.packedIndex += 1
            return
        }

        .appendByte(7)
        .appendVarint(bytes.count)
        .appendBytes(bytes)
    }

    #[Swag.NoDoc]
    mtd setRootType(type: typeinfo) fail
    {
        if not Reflection.isStruct(type)
        {
            fail SerializationError{"TagBin v2 root must be a struct"}
        }

        if Reflection.hasAttribute(type, Serialization.Compress)
        {
            fail UnsupportedFormatError{"TagBin v2 compression is not implemented"}
        }

        .rootPlan = try .planFor(assume cast(*const Swag.TypeInfoStruct, type))
    }

    #[Swag.NoDoc]
    mtd isTextual()->bool => false

    #[Swag.NoDoc]
    mtd startWrite(output: *ConcatBuffer)
    {
        .output = output
        .bytes.clear()
        .frames.clear()
        .records.clear()
        .rootPending = false
        .writeError  = false
        .valueNodes  = 0
        .activeDepth = 0
    }

    #[Swag.NoDoc]
    mtd beginRoot()
    {
        let plan = .rootPlan
        if not plan
        {
            .writeError = true
            return
        }

        .bytes.add("SWAGTB2\0")
        var stream = ByteStream.openWrite(ref .bytes)
        stream.setPosition(.bytes.count)
        stream.writeLittleEndian(2_u16)
        stream.writeLittleEndian(0_u16)
        stream.writeLittleEndian(0_u32)
        .bytes.add(plan.typeId.bytes)
        stream = ByteStream.openWrite(ref .bytes)
        stream.setPosition(.bytes.count)
        stream.writeLittleEndian(plan.version)
        stream.writeLittleEndian(0_u64)
        stream.writeLittleEndian(0_u32)
        .rootPending = true
    }

    #[Swag.NoDoc]
    mtd endRoot() fail
    {
        if .frames.count or .records.count or .rootPending
        {
            fail SerializationError{"TagBin v2 document has unclosed values"}
        }

        if .bytes.count > Serialization.TagBin2.MaxDocumentBytes
        {
            fail SerializationError{"TagBin v2 document exceeds the document limit"}
        }

        if .writeError
        {
            fail SerializationError{"TagBin v2 document contains an unsupported or invalid value"}
        }

        var stream = ByteStream.openWrite(ref .bytes)
        stream.setPosition(36)
        stream.writeLittleEndian(.bytes.count - Serialization.TagBin2.HeaderSize)
        stream.writeLittleEndian(Hash.crc32c(.bytes.toSlice()[Serialization.TagBin2.HeaderSize to]))
        let output = unwrap .output
        output.addBytes(.bytes.toSlice())
        .rootPending = false
    }

    // Begins a record body. Root type metadata lives in the document header; nested records
    // carry their own type ID and version in a kind-11 value.
    #[Swag.NoDoc]
    mtd beginStruct(type: *const Swag.TypeInfoStruct, data: maybe [*] const u8)->bool fail
    {
        let plan = try .planFor(type)
        return try .beginStructWithPlan(data, plan)
    }

    // The encoder already resolves the plan to enumerate fields. Reuse it here rather than
    // entering the global plan cache a second time for every nested record.
    #[Swag.NoDoc]
    mtd beginStructWithPlan(data: maybe [*] const u8, plan: *const Serialization.TagBin2Plan)->bool fail
    {
        let isRoot = .rootPending and .records.isEmpty()
        var record: TagBin2WriteRecord
        record.isRoot = isRoot
        if plan.fields.count > Serialization.TagBin2.MaxItems
        {
            fail SerializationError{"TagBin v2 record exceeds the item limit"}
        }

        if plan.hasUnknownFields
        {
            record.sidecar = assume cast(*const Array!{Serialization.UnknownField},
                                         unwrap data + plan.unknownFieldsOffset)
            let sidecar = record.sidecar
            if sidecar.count > Serialization.TagBin2.MaxItems
            {
                fail SerializationError{"TagBin v2 unknown-field sidecar exceeds the item limit"}
            }

            for unknown, index in sidecar.toSlice()
            {
                if unknown.ownsStringView
                {
                    continue
                }

                if not unknown.id or plan.fieldById(unknown.id)
                {
                    fail SerializationError{"TagBin v2 unknown field ID is invalid or collides with a known field"}
                }

                record.unknownOrder.add(index)
            }

            let sidecarForSort = assume cast(*const Array!{Serialization.UnknownField},
                                             record.sidecar)
            record.unknownOrder.sort(func|sidecar = sidecarForSort|(left, right: u64)->s32 =>
                                     sidecar[left].id <=> sidecar[right].id)

            var previous = 0_u32
            for index in record.unknownOrder
            {
                let id = sidecar[index].id
                if id == previous
                {
                    fail SerializationError{"TagBin v2 unknown field IDs must be unique"}
                }

                previous = id
                record.unknownCount += 1
            }
        }

        if record.unknownCount > Serialization.TagBin2.MaxItems - plan.fields.count
        {
            fail SerializationError{"TagBin v2 record exceeds the item limit"}
        }

        if isRoot
        {
            if plan.typeId != (unwrap .rootPlan).typeId
            {
                fail SerializationError{"TagBin v2 root type does not match the selected schema"}
            }

            .rootPending = false
            .appendVarint(plan.fields.count + record.unknownCount)
            .records.add(#move record)
            return false
        }

        .beginLengthFrame(11)
        .bytes.add(plan.typeId.bytes)
        .appendVarint(plan.version)
        .appendVarint(plan.fields.count + record.unknownCount)
        .records.add(#move record)
        return false
    }

    private mtd emitNextUnknown()
    {
        let record = .records.backPtr()
        if not record.sidecar
        {
            return
        }

        let sidecar = record.sidecar
        if record.nextUnknown >= record.unknownOrder.count
        {
            return
        }

        let unknown = sidecar[record.unknownOrder[record.nextUnknown]]
        record.nextUnknown += 1
        if unknown.ownsStringView
        {
            return
        }

        let raw = Serialization.TagBin2.encodeValueBytesWithBudget(ref unknown.value, ref .valueNodes, .records.count)
        if raw.isEmpty()
        {
            .writeError = true
            return
        }

        .appendVarint(unknown.id)
        let offset  = .reserveLength()
        let payload = .bytes.count
        .appendBytes(raw.toSlice())
        .patchLength(offset, payload)
    }

    private mtd emitUnknownBefore(id: u32) fail
    {
        let record = .records.backPtr()
        if not record.sidecar
        {
            return
        }

        let sidecar = record.sidecar
        while record.nextUnknown < record.unknownOrder.count
        {
            let unknown = sidecar[record.unknownOrder[record.nextUnknown]]
            if unknown.ownsStringView
            {
                record.nextUnknown += 1
                continue
            }

            if unknown.id == id
            {
                fail SerializationError{"TagBin v2 unknown field ID collides with a known field"}
            }

            if unknown.id > id
            {
                return
            }

            .emitNextUnknown()
        }
    }

    #[Swag.NoDoc]
    mtd endStruct()
    {
        if .records.isEmpty()
        {
            return
        }

        let record = .records.backPtr()
        if record.sidecar
        {
            while record.nextUnknown < record.unknownOrder.count
            {
                // End-of-record cleanup is nofail; invalid unknown values surface from endRoot.
                .emitNextUnknown()
            }
        }

        let isRoot = record.isRoot
        discard .records.popBack()
        if not isRoot
        {
            let frame = .frames.popBack()
            .patchLength(frame.lengthOffset, frame.payloadStart)
        }
    }

    #[Swag.NoDoc]
    mtd beginElement(value: Swag.TypeValue) fail
    {
        let idValue = Reflection.attributeValue(value, Serialization.TagBinFieldId, "value")
        if idValue == null
        {
            fail SerializationError{"TagBin v2 field needs Serialization.TagBinFieldId"}
        }

        let id = assume cast(u32, idValue)
        if not id
        {
            fail SerializationError{"TagBin v2 field ID cannot be zero"}
        }

        if Reflection.hasAttribute(value, Serialization.Compress) or
           Reflection.hasAttribute(value.pointedType, Serialization.Compress)
        {
            fail UnsupportedFormatError{"TagBin v2 field compression is not implemented"}
        }

        try .beginElementId(id)
    }

    #[Swag.NoDoc]
    mtd beginElementId(id: u32) fail
    {
        if not id
        {
            fail SerializationError{"TagBin v2 field ID cannot be zero"}
        }

        try .emitUnknownBefore(id)
        .appendVarint(id)
        let lengthOffset = .reserveLength()
        .frames.add({lengthOffset: lengthOffset, payloadStart: .bytes.count, field: true,
                     packedCode: Serialization.TagBin2.PackedUnsupported,
                     packedCount: 0, packedIndex: 0, packedStart: 0})
    }

    #[Swag.NoDoc]
    mtd endElement(_: Swag.TypeValue)
    {
        .endElementId()
    }

    #[Swag.NoDoc]
    mtd endElementId()
    {
        let frame = .frames.popBack()
        .patchLength(frame.lengthOffset, frame.payloadStart)
    }

    private mtd beginPlannedField(id: u32, length: u64) fail
    {
        if not id or length > Serialization.TagBin2.MaxValueBytes
        {
            fail SerializationError{"TagBin v2 planned field framing is invalid"}
        }

        .appendVarint(id)
        .appendVarint(length)
    }

    #[Swag.NoDoc]
    mtd preparePlannedField(id: u32, kind: Serialization.TagBin2PlanWriteKind)->bool fail
    {
        if kind == .Unsupported
        {
            return false
        }

        if not id
        {
            fail SerializationError{"TagBin v2 field ID cannot be zero"}
        }

        try .emitUnknownBefore(id)
        return true
    }

    #[Swag.NoDoc]
    mtd writePlannedField(id: u32, kind: Serialization.TagBin2PlanWriteKind, data: maybe [*] const u8)->bool fail
    {
        switch kind
        {
        case .Boolean:
            if not data
            {
                fail SerializationError{"missing data for planned TagBin2 boolean field"}
            }

            try .beginPlannedField(id, 2)
            .appendByte(deref cast(*const bool, data) ? 2 : 1)
            .appendByte(0)
            return true

        case .Signed64:
            if not data
            {
                fail SerializationError{"missing data for planned TagBin2 s64 field"}
            }

            let value = deref cast(*const s64, data)
            var zigzag: u64
            if value >= 0
            {
                zigzag = cast(u64, value) * 2
            }
            else
            {
                zigzag = cast(u64, -(value + 1)) * 2 + 1
            }

            let payloadWidth = .varintWidth(zigzag)
            try .beginPlannedField(id, 2 + payloadWidth)
            .appendByte(3)
            .appendVarint(payloadWidth)
            .appendVarint(zigzag)
            return true

        case .Text:
            if not data
            {
                fail SerializationError{"missing data for planned TagBin2 text field"}
            }

            let text  = cast(*const Core.String, data).toString()
            let bytes = cast([..] const u8, text)
            if bytes.count > Serialization.TagBin2.MaxStringBytes or not Utf8.isValid(bytes)
            {
                // Generic writeText records a deferred writer error that endRoot reports.
                .writeError = true
                return true
            }

            let nodeLength = 1 + .varintWidth(bytes.count) + bytes.count
            try .beginPlannedField(id, nodeLength)
            .appendByte(7)
            .appendVarint(bytes.count)
            .appendBytes(bytes)
            return true

        case .Bytes:
            if not data
            {
                fail SerializationError{"missing data for planned TagBin2 byte array field"}
            }

            let array = cast(*const Array!{u8}, data)
            if array.count > Serialization.TagBin2.MaxValueBytes or
               (not array.buffer and array.count)
            {
                fail SerializationError{"TagBin v2 byte value is invalid or exceeds the limit"}
            }

            let nodeLength = 1 + .varintWidth(array.count) + array.count
            if nodeLength > Serialization.TagBin2.MaxValueBytes
            {
                // Match the generic frame path, which reports oversized values at endRoot.
                .writeError = true
                return true
            }

            try .beginPlannedField(id, nodeLength)
            .appendByte(8)
            .appendVarint(array.count)
            if array.count
            {
                .appendBytes(Swag.makeSlice(array.buffer, array.count))
            }

            return true

        default:
            return false
        }
    }

    #[Swag.NoDoc]
    mtd beginSequence(typeElem: maybe typeinfo, data: maybe *const void, count: u64)->bool fail
    {
        if count > Serialization.TagBin2.MaxItems
        {
            fail SerializationError{"TagBin v2 array exceeds the item limit"}
        }

        var subtype = Serialization.TagBin2.PackedUnsupported
        if count and typeElem
        {
            let sequenceType        = Reflection.resolveAliases(typeElem)
            let dynamicElementType  = Reflection.dynamicArrayElementType(sequenceType)
            let declaredElementType = dynamicElementType ? dynamicElementType : sequenceType
            let isEnum              = Reflection.isEnum(declaredElementType)
            let elementType         = Reflection.enumUnderlyingType(declaredElementType)
            if elementType == #typeof(bool)
            {
                subtype = Serialization.TagBin2.PackedBool
            }
            else if elementType == #typeof(s8) or
                    elementType == #typeof(s16) or
                    elementType == #typeof(s32) or
                    elementType == #typeof(s64)
            {
                subtype = Serialization.TagBin2.PackedSigned
            }
            else if elementType == #typeof(u16) or
                    elementType == #typeof(u32) or
                    elementType == #typeof(u64) or
                    elementType == #typeof(rune) or
                    (isEnum and elementType == #typeof(u8))
            {
                subtype = Serialization.TagBin2.PackedUnsigned
            }
            else if elementType == #typeof(f32)
            {
                subtype = Serialization.TagBin2.PackedFloat32
            }
            else if elementType == #typeof(f64)
            {
                subtype = Serialization.TagBin2.PackedFloat64
            }
            else if elementType == #typeof(string) or elementType == #typeof(String)
            {
                subtype = Serialization.TagBin2.PackedText
            }
        }

        if subtype != Serialization.TagBin2.PackedUnsupported
        {
            if .valueNodes > Serialization.TagBin2.MaxNodes or
               count > Serialization.TagBin2.MaxNodes - .valueNodes
            {
                .writeError = true
                return false
            }

            .appendByte(Serialization.TagBin2.PackedArrayKind)
            let lengthOffset = .reserveLength()
            let payloadStart = .bytes.count
            .appendByte(subtype)
            .appendVarint(count)
            .frames.add({lengthOffset: lengthOffset, payloadStart: payloadStart, field: false,
                         packedCode: subtype, packedCount: count, packedIndex: 0,
                         packedStart: .bytes.count})

            // s32 is the dominant homogeneous numeric array in static workloads. Encode
            // its packed varints here to avoid a reflected writeValue dispatch per item.
            let fastSequenceType = Reflection.resolveAliases(unwrap typeElem)
            let fastDynamicType  = Reflection.dynamicArrayElementType(fastSequenceType)
            let fastDeclaredType = fastDynamicType ? fastDynamicType : fastSequenceType
            if subtype == Serialization.TagBin2.PackedSigned and
               not Reflection.isEnum(fastDeclaredType) and
               Reflection.enumUnderlyingType(fastDeclaredType) == #typeof(s32)
            {
                if .activeDepth > Serialization.TagBin2.MaxDepth or
                   not data or
                   .valueNodes > Serialization.TagBin2.MaxNodes or
                   count > Serialization.TagBin2.MaxNodes - .valueNodes
                {
                    .writeError = true
                    return true
                }

                var values: [*] const s32
                if fastDynamicType
                {
                    let array = assume cast(*const Array!{u8}, data)
                    values = assume cast([*] const s32, array.buffer)
                }
                else
                {
                    values = assume cast([*] const s32, data)
                }

                .valueNodes += count
                let maximumBytes = count * 5
                if maximumBytes > Serialization.TagBin2.MaxDocumentBytes or
                   .bytes.count > Serialization.TagBin2.MaxDocumentBytes - maximumBytes
                {
                    .writeError = true
                    return true
                }

                .bytes.reserve(.bytes.count + maximumBytes)
                let start  = .bytes.count
                var cursor = 0_u64
                var output = .bytes.storage() + start
                var frame  = .frames.backPtr()
                for count
                {
                    // ZigZag in u32 bits is sufficient for every s32 value and avoids
                    // widening, sign branching, per-byte bounds checks, and per-element
                    // packed-frame bookkeeping.
                    let raw     = cast #wrap (u32, deref values)
                    let zigzag  = (raw << 1) ^ (0_u32 - #wrap (raw >> 31))
                    var encoded = zigzag
                    while encoded >= 0x80
                    {
                        output[cursor] = cast(u8, (encoded & 0x7F) | 0x80)
                        cursor         += 1
                        encoded        >>= 7
                    }

                    output[cursor] = cast(u8, encoded)
                    cursor         += 1
                    values         += 1
                }

                .bytes.count      += cursor
                frame.packedIndex = count
                return true
            }

            return false
        }

        .beginLengthFrame(9)
        .appendVarint(count)
        return false
    }

    #[Swag.NoDoc]
    mtd endSequence()
    {
        let frame = .frames.popBack()
        if frame.packedCode != Serialization.TagBin2.PackedUnsupported and
           frame.packedIndex != frame.packedCount
        {
            .writeError = true
        }

        .patchLength(frame.lengthOffset, frame.payloadStart)
    }

    #[Swag.NoDoc]
    mtd beginSection(_: Serialization.SectionKind) fail
    {
        fail UnsupportedFormatError{"TagBin v2 custom sections are not implemented"}
    }

    #[Swag.NoDoc]
    mtd endSection() {}

    #[Swag.NoDoc]
    mtd beginValue()
    {
        .activeDepth += 1
        if .rootPending and .records.isEmpty()
        {
            // The root record body is not itself a Value node.
            return
        }

        .valueNodes += 1
        if .valueNodes > Serialization.TagBin2.MaxNodes
        {
            .writeError = true
        }

        if .activeDepth > Serialization.TagBin2.MaxDepth + 1
        {
            .writeError = true
        }
    }

    #[Swag.NoDoc]
    mtd endValue()
    {
        if .activeDepth
        {
            .activeDepth -= 1
        }
    }

    #[Swag.NoDoc]
    mtd cancelValueNode()
    {
        if .valueNodes
        {
            .valueNodes -= 1
        }
    }

    #[Swag.NoDoc]
    mtd writeNative!{NT}(value: NT)
    {
        #static switch NT
        {
        case bool:   .writeBool(value)
        case u8:     .writeU8(value)
        case u16:    .writeU16(value)
        case u32:    .writeU32(value)
        case u64:    .writeU64(value)
        case s8:     .writeS8(value)
        case s16:    .writeS16(value)
        case s32:    .writeS32(value)
        case s64:    .writeS64(value)
        case rune:   .writeRune(value)
        case f32:    .writeF32(value)
        case f64:    .writeF64(value)
        case string: .writeText(value)
        default:     .writeError = true
        }
    }

    #[Swag.NoDoc]
    mtd writeBufferU8(data: maybe [*] const u8, count: u64) fail
    {
        if count > Serialization.TagBin2.MaxValueBytes or (not data and count)
        {
            fail SerializationError{"TagBin v2 byte value is invalid or exceeds the limit"}
        }

        .appendByte(8)
        .appendVarint(count)
        if count
        {
            .appendBytes(Swag.makeSlice(unwrap data, count))
        }
    }

    #[Swag.NoDoc]
    mtd writeBool(value: bool)
    {
        if not .frames.isEmpty() and .frames.back().packedCode == Serialization.TagBin2.PackedBool
        {
            let frame = .frames.backPtr()
            if frame.packedIndex >= frame.packedCount
            {
                .writeError = true
                return
            }

            if frame.packedIndex % 8 == 0
            {
                .appendByte(0)
                if .writeError
                {
                    return
                }
            }

            if value
            {
                let offset = frame.packedStart + frame.packedIndex / 8
                .bytes[offset] |= cast(u8, 1_u32 << cast(u32, frame.packedIndex % 8))
            }

            frame.packedIndex += 1
            return
        }

        .appendByte(cast(u8, value ? 2 : 1))
        .appendByte(0)
    }

    #[Swag.NoDoc]
    mtd writeS8(value: s8) => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeS16(value: s16) => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeS32(value: s32) => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeS64(value: s64) => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeU8(value: u8) => .writeUnsigned(value)
    #[Swag.NoDoc]
    mtd writeU16(value: u16) => .writeUnsigned(value)
    #[Swag.NoDoc]
    mtd writeU32(value: u32) => .writeUnsigned(value)
    #[Swag.NoDoc]
    mtd writeU64(value: u64) => .writeUnsigned(value)

    #[Swag.NoDoc]
    mtd writeF32(value: f32)
    {
        let bits = cast #bit (u32, value)
        if not .frames.isEmpty() and .frames.back().packedCode == Serialization.TagBin2.PackedFloat32
        {
            let frame = .frames.backPtr()
            if frame.packedIndex >= frame.packedCount
            {
                .writeError = true
                return
            }

            .appendFixed(cast(u64, bits), 4)
            frame.packedIndex += 1
            return
        }

        .appendByte(5)
        .appendByte(4)
        .appendFixed(cast(u64, bits), 4)
    }

    #[Swag.NoDoc]
    mtd writeF64(value: f64)
    {
        let bits = cast #bit (u64, value)
        if not .frames.isEmpty() and .frames.back().packedCode == Serialization.TagBin2.PackedFloat64
        {
            let frame = .frames.backPtr()
            if frame.packedIndex >= frame.packedCount
            {
                .writeError = true
                return
            }

            .appendFixed(bits, 8)
            frame.packedIndex += 1
            return
        }

        .appendByte(6)
        .appendByte(8)
        .appendFixed(bits, 8)
    }

    #[Swag.NoDoc]
    mtd writeString(value: maybe string)
    {
        if not value
        {
            .appendByte(0)
            .appendByte(0)
            return
        }

        .writeText(value)
    }

    #[Swag.NoDoc]
    mtd write(_: [*] const void, _: typeinfo) fail
    {
        fail UnsupportedFormatError{"TagBin v2 custom typed values are not implemented"}
    }
}
