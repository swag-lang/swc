#global namespace Serialization
#global namespace Write
#global public

using Swag, Core.Errors

#[Swag.NoDoc]
public struct TagBinWriteFrame
{
    lengthOffset: u64
    payloadStart: u64
    packedCode:   u8 = Serialization.TagBin.PackedUnsupported
    packedCount:  u64
    packedIndex:  u64
}

#[Swag.NoDoc]
public struct TagBinWriteRecord
{
    sidecar:      maybe *const Array!{Serialization.UnknownField}
    unknownOrder: Array!{u64}
    nextUnknown:  u64
    isRoot:       bool
}

// Direct streaming writer for the TagBin wire format. It writes typed values into a
// single owned byte buffer and backpatches lengths; it never constructs a Serialization.Value tree.
#[Swag.Opaque]
// Writes reflected structs directly to a canonical TagBin document.
struct TagBin
{
    private
    {
        output:         maybe *ConcatBuffer
        bytes:          Array!{u8}
        rootPlan:       maybe *const Serialization.TagBinPlan
        cachedPlanType: maybe *const Swag.TypeInfoStruct
        cachedPlan:     maybe *const Serialization.TagBinPlan
        rootPending:    bool
        writeError:     bool
        valueNodes:     u64
        activeDepth:    u64
        frames:         Array!{TagBinWriteFrame}
        records:        Array!{TagBinWriteRecord}
    }
}

impl TagBin
{
    #[Swag.NoDoc]
    mtd planIfCached(type: *const Swag.TypeInfoStruct)->maybe *const Serialization.TagBinPlan
    {
        if .cachedPlanType == type and .cachedPlan
        {
            return .cachedPlan
        }

        let plan = Serialization.tagBinPlanIfCached(type)
        if plan
        {
            .cachedPlanType = type
            .cachedPlan     = plan
        }

        return plan
    }

    #[Swag.NoDoc]
    mtd planFor(type: *const Swag.TypeInfoStruct)->*const Serialization.TagBinPlan fail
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

    private mtd appendVarint(value: u64)
    {
        var bytes: [Serialization.TagBin.MaxVarintBytes] u8
        let width = Serialization.TagBin.putVarint(cast([*] u8, ref bytes), value)
        .appendBytes(bytes[until width])
    }

    private mtd appendByte(value: u8)
    {
        if .writeError or .bytes.count >= Serialization.TagBin.MaxDocumentBytes
        {
            .writeError = true
            return
        }

        .bytes.add(value)
    }

    private mtd appendBytes(bytes: [..] const u8)
    {
        if .writeError or
           bytes.count > Serialization.TagBin.MaxDocumentBytes or
           .bytes.count > Serialization.TagBin.MaxDocumentBytes - bytes.count
        {
            .writeError = true
            return
        }

        .bytes.add(bytes)
    }

    // Leaves room for a length known only once its payload is written, and opens the frame that
    // [[closeFrame]] completes.
    private mtd openFrame()
    {
        const Reserved = Serialization.TagBin.MaxVarintBytes
        let offset = .bytes.count
        if .writeError or offset > Serialization.TagBin.MaxDocumentBytes - Reserved
        {
            .writeError = true
        }
        else
        {
            discard .bytes.emplaceAddress(cast(u32, Reserved))
        }

        .frames.add({lengthOffset: offset, payloadStart: .bytes.count})
    }

    // Writes the length of the payload the current frame encloses and moves the payload next to it.
    private mtd closeFrame()
    {
        let frame = .frames.popBack()
        if .writeError
        {
            return
        }

        let length = .bytes.count - frame.payloadStart
        if length > Serialization.TagBin.MaxValueBytes
        {
            .writeError = true
            return
        }

        let storage = .bytes.storage()
        let width   = Serialization.TagBin.putVarint(storage + frame.lengthOffset, length)
        let target  = frame.lengthOffset + width
        Memory.copyOverlapping(storage + target, storage + frame.payloadStart, length)
        .bytes.count = target + length
    }

    // Accounts for one more element of the current packed array when its subtype is `subtype`.
    // Returns null when the value to write is not such an element.
    private mtd packedFrame(subtype: u8)->maybe *TagBinWriteFrame
    {
        if .frames.isEmpty() or .frames.back().packedCode != subtype
        {
            return null
        }

        let frame = .frames.backPtr()
        if frame.packedIndex >= frame.packedCount
        {
            .writeError = true
        }

        frame.packedIndex += 1
        return frame
    }

    #[Swag.NoDoc]
    mtd writeSigned(value: s64)
        where ends .bytes
    {
        .writeInteger(3, Serialization.TagBin.PackedSigned, Serialization.TagBin.zigzag(value))
    }

    #[Swag.NoDoc]
    mtd writeUnsigned(value: u64)
        where ends .bytes
    {
        .writeInteger(4, Serialization.TagBin.PackedUnsigned, value)
    }

    private mtd writeInteger(kind, subtype: u8, code: u64)
    {
        var bytes: [2 + Serialization.TagBin.MaxVarintBytes] u8
        let width = Serialization.TagBin.putVarint(cast([*] u8, ref bytes) + 2, code)
        if .packedFrame(subtype)
        {
            .appendBytes(bytes[2 until 2 + width])
            return
        }

        bytes[0] = kind
        bytes[1] = cast(u8, width)
        .appendBytes(bytes[until 2 + width])
    }

    // Writes a value whose payload has the fixed size of `bits`.
    private mtd writeBits!{T}(kind, subtype: u8, bits: T)
    {
        if not .packedFrame(subtype)
        {
            .appendByte(kind)
            .appendByte(#sizeof(T))
        }

        var wire = Math.nativeToLittleEndian(bits)
        .appendBytes(Swag.makeSlice(cast([*] const u8, ref wire), #sizeof(T)))
    }

    #[Swag.NoDoc]
    mtd writeRune(value: rune)
        where ends .bytes
    {
        if not Utf8.isValidRune(value)
        {
            .writeError = true
        }

        .writeU32(cast(u32, value))
    }

    #[Swag.NoDoc]
    mtd writeText(value: string)
        where ends .bytes
    {
        let bytes = cast([..] const u8, value)
        if bytes.count > Serialization.TagBin.MaxStringBytes or not Utf8.isValid(bytes)
        {
            .writeError = true
            return
        }

        if not .packedFrame(Serialization.TagBin.PackedText)
        {
            .appendByte(7)
        }

        .appendVarint(bytes.count)
        .appendBytes(bytes)
    }

    #[Swag.NoDoc]
    mtd setRootType(type: typeinfo) fail
    {
        if not Reflection.isStruct(type)
        {
            fail SerializationError{"TagBin root must be a struct"}
        }

        if Reflection.hasAttribute(type, Serialization.Compress)
        {
            fail UnsupportedFormatError{"TagBin compression is not implemented"}
        }

        .rootPlan = try .planFor(assume cast(*const Swag.TypeInfoStruct, type))
    }

    #[Swag.NoDoc]
    mtd isTextual()->bool => false

    #[Swag.NoDoc]
    mtd startWrite(output: *ConcatBuffer)
        where .output keeps output
        where ends .records
        where ends .bytes
        where ends .frames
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

        Serialization.TagBin.beginDocument(ref .bytes, plan.typeId, plan.version)
        .rootPending = true
    }

    #[Swag.NoDoc]
    mtd endRoot() fail
        where ends .output.firstBucket
    {
        if .frames.count or .records.count or .rootPending
        {
            fail SerializationError{"TagBin document has unclosed values"}
        }

        if .bytes.count > Serialization.TagBin.MaxDocumentBytes
        {
            fail SerializationError{"TagBin document exceeds the document limit"}
        }

        if .writeError
        {
            fail SerializationError{"TagBin document contains an unsupported or invalid value"}
        }

        Serialization.TagBin.finishDocument(ref .bytes)
        (unwrap .output).addBytes(.bytes.toSlice())
        .rootPending = false
    }

    // Begins a record body. Root type metadata lives in the document header; nested records
    // carry their own type ID and version in a kind-11 value.
    #[Swag.NoDoc]
    mtd beginStruct(type: *const Swag.TypeInfoStruct, data: maybe [*] const u8)->bool fail
        where ends .bytes
        where ends .frames
    {
        let plan = try .planFor(type)
        return try .beginStructWithPlan(data, plan)
    }

    // The encoder already resolves the plan to enumerate fields. Reuse it here rather than
    // entering the global plan cache a second time for every nested record.
    #[Swag.NoDoc]
    mtd beginStructWithPlan(data: maybe [*] const u8, plan: *const Serialization.TagBinPlan)->bool fail
        where .records keeps data
        where ends .bytes
        where ends .frames
        where .bytes apart from data, plan
        where .frames apart from data, plan
    {
        let isRoot = .rootPending and .records.isEmpty()
        var record: TagBinWriteRecord
        record.isRoot = isRoot
        if plan.fields.count > Serialization.TagBin.MaxItems
        {
            fail SerializationError{"TagBin record exceeds the item limit"}
        }

        if plan.hasUnknownFields
        {
            let sidecar = cast(*const Array!{Serialization.UnknownField}, unwrap data + plan.unknownFieldsOffset)
            record.sidecar = sidecar
            if sidecar.count > Serialization.TagBin.MaxItems
            {
                fail SerializationError{"TagBin unknown-field sidecar exceeds the item limit"}
            }

            for ref unknown, index in sidecar.toSlice() where not unknown.ownsStringView
            {
                if not unknown.id or plan.fieldById(unknown.id)
                {
                    fail SerializationError{"TagBin unknown field ID is invalid or collides with a known field"}
                }

                record.unknownOrder.add(index)
            }

            record.unknownOrder.sort(func|sidecar|(left, right: u64)->s32 => sidecar[left].id <=> sidecar[right].id)
            var previous: u32
            for index in record.unknownOrder
            {
                let id = sidecar[index].id
                if id == previous
                {
                    fail SerializationError{"TagBin unknown field IDs must be unique"}
                }

                previous = id
            }
        }

        let fieldCount = plan.fields.count + record.unknownOrder.count
        if fieldCount > Serialization.TagBin.MaxItems
        {
            fail SerializationError{"TagBin record exceeds the item limit"}
        }

        if isRoot
        {
            if plan.typeId != (unwrap .rootPlan).typeId
            {
                fail SerializationError{"TagBin root type does not match the selected schema"}
            }

            .rootPending = false
        }
        else
        {
            .appendByte(11)
            .openFrame()
            .appendBytes(plan.typeId.bytes)
            .appendVarint(plan.version)
        }

        .appendVarint(fieldCount)
        .records.add(#move record)
        return false
    }

    // Writes the retained unknown fields whose ID is below `limit`.
    private mtd emitUnknownBefore(limit: u64)
    {
        let record = .records.backPtr()
        if not record.sidecar
        {
            return
        }

        let sidecar = record.sidecar
        while record.nextUnknown < record.unknownOrder.count
        {
            let unknown = ref sidecar[record.unknownOrder[record.nextUnknown]]
            if unknown.id >= limit
            {
                return
            }

            record.nextUnknown += 1
            let raw = Serialization.TagBin.encodeValueBytesWithBudget(ref unknown.value, ref .valueNodes, .records.count)
            if raw.isEmpty()
            {
                .writeError = true
                return
            }

            .appendVarint(unknown.id)
            .appendVarint(raw.count)
            .appendBytes(raw.toSlice())
        }
    }

    #[Swag.NoDoc]
    mtd endStruct()
        where ends .frames
        where ends .records
        where ends .bytes
    {
        if .records.isEmpty()
        {
            return
        }

        // Closing a record cannot fail; invalid unknown values surface from [[endRoot]].
        .emitUnknownBefore(Swag.U64.Max)
        let isRoot = .records.back().isRoot
        discard .records.popBack()
        if not isRoot
        {
            .closeFrame()
        }
    }

    #[Swag.NoDoc]
    mtd beginElement(value: Swag.TypeValue) fail
        where ends .frames
        where ends .bytes
    {
        let idValue = Reflection.attributeValue(value, Serialization.TagBinFieldId, "value")
        if idValue == null
        {
            fail SerializationError{"TagBin field needs Serialization.TagBinFieldId"}
        }

        let id = assume cast(u32, idValue)
        if not id
        {
            fail SerializationError{"TagBin field ID cannot be zero"}
        }

        if Reflection.hasAttribute(value, Serialization.Compress) or
           Reflection.hasAttribute(value.pointedType, Serialization.Compress)
        {
            fail UnsupportedFormatError{"TagBin field compression is not implemented"}
        }

        try .beginElementId(id)
    }

    #[Swag.NoDoc]
    mtd beginElementId(id: u32) fail
        where ends .frames
        where ends .bytes
    {
        if not id
        {
            fail SerializationError{"TagBin field ID cannot be zero"}
        }

        .emitUnknownBefore(id)
        .appendVarint(id)
        .openFrame()
    }

    #[Swag.NoDoc]
    mtd endElement(_: Swag.TypeValue)
        where ends .frames
    {
        .endElementId()
    }

    #[Swag.NoDoc]
    mtd endElementId()
        where ends .frames
    {
        .closeFrame()
    }

    private mtd beginPlannedField(id: u32, length: u64) fail
    {
        if not id or length > Serialization.TagBin.MaxValueBytes
        {
            fail SerializationError{"TagBin planned field framing is invalid"}
        }

        .appendVarint(id)
        .appendVarint(length)
    }

    // Writes a field whose value is a text or a byte string.
    private mtd writePlannedBlob(id: u32, kind: u8, bytes: [..] const u8) fail
    {
        let nodeLength = 1 + Serialization.varintWidth(bytes.count) + bytes.count
        if nodeLength > Serialization.TagBin.MaxValueBytes
        {
            // The general frame path also reports an oversized value from `endRoot`.
            .writeError = true
            return
        }

        try .beginPlannedField(id, nodeLength)
        .appendByte(kind)
        .appendVarint(bytes.count)
        .appendBytes(bytes)
    }

    #[Swag.NoDoc]
    mtd preparePlannedField(id: u32, kind: Serialization.TagBinPlanWriteKind)->bool fail
        where ends .bytes
    {
        if kind == .Unsupported
        {
            return false
        }

        if not id
        {
            fail SerializationError{"TagBin field ID cannot be zero"}
        }

        .emitUnknownBefore(id)
        return true
    }

    #[Swag.NoDoc]
    mtd writePlannedField(id: u32, kind: Serialization.TagBinPlanWriteKind, data: maybe [*] const u8)->bool fail
        where ends .bytes
        where .bytes apart from data
    {
        if kind == .Unsupported
        {
            return false
        }

        if not data
        {
            fail SerializationError{"missing data for planned TagBin field"}
        }

        switch kind
        {
        case .Boolean:
            try .beginPlannedField(id, 2)
            .appendByte(deref cast(*const bool, data) ? 2 : 1)
            .appendByte(0)
            return true

        case .Signed64:
            let code         = Serialization.TagBin.zigzag(deref cast(*const s64, data))
            let payloadWidth = Serialization.varintWidth(code)
            try .beginPlannedField(id, 2 + payloadWidth)
            .appendByte(3)
            .appendVarint(payloadWidth)
            .appendVarint(code)
            return true

        case .Text:
            let text  = cast(*const Core.String, data).toString()
            let bytes = cast([..] const u8, text)
            if bytes.count > Serialization.TagBin.MaxStringBytes or not Utf8.isValid(bytes)
            {
                // Generic writeText records a deferred writer error that endRoot reports.
                .writeError = true
                return true
            }

            try .writePlannedBlob(id, 7, bytes)
            return true

        case .Bytes:
            let array = cast(*const Array!{u8}, data)
            if array.count > Serialization.TagBin.MaxValueBytes or
               (not array.buffer and array.count)
            {
                fail SerializationError{"TagBin byte value is invalid or exceeds the limit"}
            }

            try .writePlannedBlob(id, 8, array.toSlice())
            return true

        default:
            return false
        }
    }

    #[Swag.NoDoc,
        Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]

    mtd beginSequence(typeElem: maybe typeinfo, data: maybe *const void, count: u64)->bool fail
        where ends .frames
        where ends .bytes
    {
        if count > Serialization.TagBin.MaxItems
        {
            fail SerializationError{"TagBin array exceeds the item limit"}
        }

        // An empty array and an array of unpacked elements travel as a plain sequence of values.
        var subtype = Serialization.TagBin.PackedUnsupported
        var sequenceType: maybe typeinfo
        if count and typeElem
        {
            sequenceType = Reflection.resolveAliases(typeElem)
            subtype      = Serialization.TagBin.packedSubtype(Reflection.dynamicArrayElementType(sequenceType) orelse sequenceType)
        }

        if subtype != Serialization.TagBin.PackedUnsupported
        {
            if .valueNodes > Serialization.TagBin.MaxNodes or
               count > Serialization.TagBin.MaxNodes - .valueNodes
            {
                .writeError = true
                return false
            }

            .appendByte(Serialization.TagBin.PackedArrayKind)
            .openFrame()
            .appendByte(subtype)
            .appendVarint(count)
            let frame = .frames.backPtr()
            frame.packedCode  = subtype
            frame.packedCount = count

            // Most numeric arrays hold s32 values: write them here instead of one reflected call each.
            let dynamicElement = Reflection.dynamicArrayElementType(sequenceType)
            if (dynamicElement orelse sequenceType) != #typeof(s32)
            {
                return false
            }

            if .writeError or .activeDepth > Serialization.TagBin.MaxDepth or not data
            {
                .writeError = true
                return true
            }

            const MaxBytesPerValue = 5
            var source = cast([*] const s32, data)
            if dynamicElement
            {
                source = cast([*] const s32, unwrap cast(*const Array!{u8}, data).buffer)
            }

            if .bytes.count + count * MaxBytesPerValue > Serialization.TagBin.MaxDocumentBytes
            {
                .writeError = true
                return true
            }

            .valueNodes += count
            .bytes.reserve(.bytes.count + count * MaxBytesPerValue)
            .bytes.count += Serialization.TagBin.putPackedS32(.bytes.storage() + .bytes.count,
                                                              source,
                                                              count)
            frame.packedIndex = count
            return true
        }

        .appendByte(9)
        .openFrame()
        .appendVarint(count)
        return false
    }

    #[Swag.NoDoc]
    mtd endSequence()
        where ends .frames
    {
        let frame = .frames.back()
        if frame.packedCode != Serialization.TagBin.PackedUnsupported and frame.packedIndex != frame.packedCount
        {
            .writeError = true
        }

        .closeFrame()
    }

    #[Swag.NoDoc]
    mtd beginSection(_: Serialization.SectionKind) fail
    {
        fail UnsupportedFormatError{"TagBin custom sections are not implemented"}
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
        if .valueNodes > Serialization.TagBin.MaxNodes or .activeDepth > Serialization.TagBin.MaxDepth + 1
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
        where ends .bytes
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
        where ends .bytes
    {
        if count > Serialization.TagBin.MaxValueBytes or (not data and count)
        {
            fail SerializationError{"TagBin byte value is invalid or exceeds the limit"}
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
        where ends .bytes
    {
        let frame = .packedFrame(Serialization.TagBin.PackedBool)
        if not frame
        {
            .appendByte(value ? 2 : 1)
            .appendByte(0)
            return
        }

        // Eight elements share a byte, the first one in its least significant bit.
        let bit = cast(u32, (frame.packedIndex - 1) % 8)
        if not bit
        {
            .appendByte(0)
        }

        if value and not .writeError
        {
            .bytes[.bytes.count - 1] |= cast(u8, 1_u32 << bit)
        }
    }

    #[Swag.NoDoc]
    mtd writeS8(value: s8)->void
        where ends .bytes => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeS16(value: s16)->void
        where ends .bytes => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeS32(value: s32)->void
        where ends .bytes => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeS64(value: s64)->void
        where ends .bytes => .writeSigned(value)
    #[Swag.NoDoc]
    mtd writeU8(value: u8)->void
        where ends .bytes => .writeUnsigned(value)
    #[Swag.NoDoc]
    mtd writeU16(value: u16)->void
        where ends .bytes => .writeUnsigned(value)
    #[Swag.NoDoc]
    mtd writeU32(value: u32)->void
        where ends .bytes => .writeUnsigned(value)
    #[Swag.NoDoc]
    mtd writeU64(value: u64)->void
        where ends .bytes => .writeUnsigned(value)

    #[Swag.NoDoc]
    mtd writeF32(value: f32)
        where ends .bytes
    {
        .writeBits(5, Serialization.TagBin.PackedFloat32, cast #bit (u32, value))
    }

    #[Swag.NoDoc]
    mtd writeF64(value: f64)
        where ends .bytes
    {
        .writeBits(6, Serialization.TagBin.PackedFloat64, cast #bit (u64, value))
    }

    #[Swag.NoDoc]
    mtd writeString(value: maybe string)
        where ends .bytes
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
        fail UnsupportedFormatError{"TagBin custom typed values are not implemented"}
    }
}
