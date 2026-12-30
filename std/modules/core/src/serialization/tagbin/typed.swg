#global public
#global namespace Serialization
#global namespace TagBin

using Swag, Core.Errors

private const TagBinTypedMaxDepth = 128_u64

// Keep the bytes at a stable address when the sidecar grows or removes older owners.
private func appendBorrowedTextOwner(sidecar: *Array!{UnknownField}, id: u32, text: string)->string
{
    let entry = sidecar.emplaceInitAddress()
    entry.id = id
    entry.ownsStringView = true
    entry.stringOwner    = String.from(text)
    entry.stringOwner.reserve(Math.max(text.count + 1, StringSmallSize + 1))
    return entry.stringOwner.toString()
}

// Removes the unknown fields an earlier decode kept, and leaves the text owners: a borrowed field
// absent from the next document keeps its view.
internal func dropUnknownFields(sidecar: *Array!{UnknownField})
    where ends sidecar
{
    var index: u64
    while index < sidecar.count
    {
        if sidecar[index].ownsStringView
        {
            index += 1
        }
        else
        {
            sidecar.removeAtOrdered(index)
        }
    }
}

// Removes the text owners of field `id` among the first `limit` entries.
private func dropTextOwners(sidecar: *Array!{UnknownField}, id: u32, limit: u64)
{
    var remaining = limit
    var index: u64
    while index < remaining
    {
        let owner = sidecar.opIndexPtr(index)
        if owner.id == id and owner.ownsStringView
        {
            sidecar.removeAtOrdered(index)
            remaining -= 1
        }
        else
        {
            index += 1
        }
    }
}

// Stores `text` in the borrowed string field at `destination`, with its bytes owned by a new
// sidecar entry. Null clears the field. The owners an earlier decode left for the same field are
// released once its view is replaced.
internal func storeBorrowedText(destination: [*] u8, sidecar: maybe *Array!{UnknownField}, id: u32, text: maybe string) fail
    where ends sidecar
{
    let view = cast(*maybe string, destination)
    if not text
    {
        deref view = null
        if sidecar
        {
            dropTextOwners(sidecar, id, sidecar.count)
        }

        return
    }

    if not sidecar
    {
        fail SerializationError{"TagBin borrowed string needs a TagBinUnknownFields sidecar"}
    }

    deref view = appendBorrowedTextOwner(sidecar, id, text)
    dropTextOwners(sidecar, id, sidecar.count - 1)
}

private func tagBinSchemaVersion(type: *const Swag.TypeInfoStruct)->u32
{
    let value = Reflection.attributeValue(type, Serialization.Version, "v")
    if value == null
    {
        return 0
    }

    return assume cast(u32, value)
}

private func tagBinFieldId(field: *const Swag.TypeField)->u32 fail
{
    let value = Reflection.attributeValue(field, Serialization.TagBinFieldId, "value")
    if value == null
    {
        fail SerializationError{"TagBin serialized field is missing Serialization.TagBinFieldId", field: field.toValue()}
    }

    let id = assume cast(u32, value)
    if not id
    {
        fail SerializationError{"TagBin field ID cannot be zero", field: field.toValue()}
    }

    return id
}

private func tagBinUnknownFieldsField(type: *const Swag.TypeInfoStruct)->maybe *const Swag.TypeField
{
    for field in type.fields where Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
    {
        return field
    }

    return null
}

private func tagBinCheckEnum(type: maybe typeinfo, data: [*] const u8) fail
{
    if Reflection.isEnum(type) and
       not Reflection.hasAttribute(type, Swag.EnumFlags) and
       not Reflection.hasAttribute(type, Swag.Incomplete) and
       not Reflection.hasDeclaredValue(type, data)
    {
        fail SerializationError{"TagBin enum value is not declared by its schema"}
    }
}

internal func tagBinIsBorrowedString(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    let resolved = Reflection.resolveAliases(type)
    return Reflection.isString(resolved) and not Reflection.isEnum(resolved)
}

// Select the direct serializer only when every nested type has the same supported
// reflected shape. Tuples and unsupported native/interface values keep the Value path.
private func tagBinDirectTypedCompatible(dataType: maybe typeinfo, depth: u64)->bool
{
    if not dataType or depth > TagBinTypedMaxDepth or isTagBinTaggedUnion(dataType)
    {
        return false
    }

    let resolved = Reflection.resolveAliases(dataType)
    let type     = Reflection.enumUnderlyingType(resolved)
    if type.kind == .Native
    {
        let native = assume cast(*const Swag.TypeInfoNative, type)
        switch native.nativeKind
        {
        case .Bool, .U8, .U16, .U32, .Rune, .U64,
             .S8, .S16, .S32, .S64, .F32, .F64, .String:
            return true

        default: return false
        }
    }

    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, type)
        return arrayType.pointedType == #typeof(u8) or
               tagBinDirectTypedCompatible(arrayType.pointedType, depth + 1)
    }

    if not Reflection.isStruct(type) or Reflection.isTuple(type)
    {
        return false
    }

    if type == Core.String
    {
        return true
    }

    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType
    {
        if elementType == #typeof(u8)
        {
            return true
        }

        if tagBinIsBorrowedString(elementType)
        {
            return false
        }

        return tagBinDirectTypedCompatible(elementType, depth + 1)
    }

    // Preserve custom serialization behavior by routing such records through the
    // existing Value conversion path.
    if Swag.makeInterface(null, type, Serialization.ISerialize) != null
    {
        return false
    }

    let structType = assume cast(*const Swag.TypeInfoStruct, type)
    for field in structType.fields where isTagBinField(field)
    {
        if not tagBinDirectTypedCompatible(field.pointedType(), depth + 1)
        {
            return false
        }
    }

    return true
}

private func encodeTypedDirect(data: *const void, type: *const Swag.TypeInfoStruct)->Array!{u8} fail
{
    var buffer:  ConcatBuffer
    var encoder: Encoder!{Write.TagBin}
    try encoder.start(ref buffer, cast(typeinfo, type))
    try encoder.writeValue(cast([*] const void, data), type)
    try encoder.end()
    return buffer.moveToArray()
}

private func decodeTypedDirect(bytes: [..] const u8, destination: *void, type: *const Swag.TypeInfoStruct) fail
{
    var decoder: Decoder!{Read.TagBin}
    try decoder.start(bytes, cast(typeinfo, type))
    let idecoder: IDecoder = decoder
    try idecoder.read(cast(*void, destination), cast(typeinfo, type))
    try decoder.end()
}

// Stores the converted value through a pointer, for callers that catch the failure in place.
internal func encodeTypedValueInto(destination: *Value, data: [*] const u8, dataType: maybe typeinfo, depth: u64) fail
    where ends destination
{
    deref destination = try encodeTypedValue(data, dataType, depth)
}

internal func encodeTypedValue(data: [*] const u8, dataType: maybe typeinfo, depth: u64)->Value fail
{
    if not dataType or depth > TagBinTypedMaxDepth
    {
        fail SerializationError{"TagBin typed value has an invalid type or exceeds the nesting limit"}
    }

    let resolved = Reflection.resolveAliases(dataType)
    let type     = Reflection.enumUnderlyingType(resolved)
    try tagBinCheckEnum(resolved, data)
    if type.kind == .Native
    {
        return try encodeTypedNative(data, type, isEnum: Reflection.isEnum(resolved))
    }

    try tagBinCheckCustomSerializer(type)
    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, type)
        return try encodeTypedSequence(data, arrayType.pointedType, arrayType.count, depth)
    }

    if type == Core.String
    {
        return try Value.fromText(cast(*const String, data).toString())
    }

    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType
    {
        let array = cast(*const Array!{u8}, data)
        let items = cast(maybe [*] const u8, array.buffer) orelse data
        return try encodeTypedSequence(items, elementType, array.count, depth)
    }

    if not Reflection.isStruct(type)
    {
        fail SerializationError{Errors.mkString(Format.toString("TagBin does not support type [[%]]", type.name))}
    }

    let structType = assume cast(*const Swag.TypeInfoStruct, type)
    if Reflection.isTuple(type)
    {
        return try encodeTypedTuple(data, structType, depth)
    }

    if isTagBinTaggedUnion(type)
    {
        return try encodeTaggedUnion(data, structType, depth)
    }

    return try encodeTypedRecord(data, structType, depth)
}

private func encodeTypedNative(data: [*] const u8, type: typeinfo, isEnum: bool)->Value fail
{
    let native = assume cast(*const Swag.TypeInfoNative, type)
    switch native.nativeKind
    {
    case .Bool:
        return Value.fromBool(deref cast(*const bool, data))

    case .U8:
        return Value.fromU64(deref cast(*const u8, data))

    case .U16:
        return Value.fromU64(deref cast(*const u16, data))

    case .U32:
        return Value.fromU64(deref cast(*const u32, data))

    case .U64:
        return Value.fromU64(deref cast(*const u64, data))

    case .S8:
        return Value.fromS64(deref cast(*const s8, data))

    case .S16:
        return Value.fromS64(deref cast(*const s16, data))

    case .S32:
        return Value.fromS64(deref cast(*const s32, data))

    case .S64:
        return Value.fromS64(deref cast(*const s64, data))

    case .F32:
        return Value.fromF32(deref cast(*const f32, data))

    case .F64:
        return Value.fromF64(deref cast(*const f64, data))

    case .Rune:
        let value = deref cast(*const rune, data)
        if not Utf8.isValidRune(value)
        {
            fail SerializationError{"TagBin rune is not a Unicode scalar value"}
        }

        return Value.fromU64(cast(u32, value))

    case .String:
        if isEnum
        {
            fail SerializationError{"TagBin typed string enums are not supported yet"}
        }

        let text = deref cast(*const maybe string, data)
        if not text and type.flags & .Nullable
        {
            return Value.nullValue()
        }

        return try Value.fromText(text orelse "")

    default:
        fail SerializationError{Errors.mkString(Format.toString("TagBin does not support native type [[%]]", type.name))}
    }
}

private func encodeTypedSequence(data: [*] const u8, elementType: typeinfo, count, depth: u64)->Value fail
{
    try requireTagBinSequenceElement(elementType)
    if elementType == #typeof(u8)
    {
        return Value.fromBytes(Swag.makeSlice(data, count))
    }

    if tagBinIsBorrowedString(elementType)
    {
        fail SerializationError{"TagBin borrowed string arrays are unsupported; use Array!{Core.String}"}
    }

    var result = Value.array()
    for index in count
    {
        var item = try encodeTypedValue(data + index * elementType.sizeof, elementType, depth + 1)
        try result.appendMove(#move item)
    }

    return result
}

private func encodeTypedTuple(data: [*] const u8, type: *const Swag.TypeInfoStruct, depth: u64)->Value fail
{
    var result = Value.array()
    for field in type.fields
    {
        if tagBinIsBorrowedString(field.pointedType())
        {
            fail SerializationError{"TagBin borrowed strings in tuples are unsupported; use Core.String"}
        }

        var item = try encodeTypedValue(data + field.offset, field.pointedType(), depth + 1)
        try result.appendMove(#move item)
    }

    return result
}

private func encodeTypedRecord(data: [*] const u8, type: *const Swag.TypeInfoStruct, depth: u64)->Value fail
{
    var result = try Value.record(try validateTagBinSchema(type), tagBinSchemaVersion(type))
    for field in type.fields where isTagBinField(field)
    {
        let fieldId    = try tagBinFieldId(field)
        var fieldValue = try encodeTypedValue(data + field.offset, field.pointedType(), depth + 1)
        expect result.addFieldMove(fieldId, #move fieldValue)
    }

    let sidecarField = tagBinUnknownFieldsField(type)
    if not sidecarField
    {
        return result
    }

    let sidecar = cast(*const Array!{Serialization.UnknownField}, data + sidecarField.offset)
    for ref unknown in sidecar.toSlice() where not unknown.ownsStringView
    {
        if result.hasField(unknown.id)
        {
            fail SerializationError{"TagBin unknown field ID collides with a known field"}
        }

        expect result.addField(unknown.id, unknown.value)
    }

    return result
}

// Rejects a type that serializes itself, whose format only the streaming encoders know.
private func tagBinCheckCustomSerializer(type: typeinfo) fail
{
    if Reflection.isStruct(type) and
       not Reflection.isTuple(type) and
       Swag.makeInterface(null, type, Serialization.ISerialize) != null
    {
        fail UnsupportedFormatError{"TagBin typed Value fallback does not support custom ISerialize implementations"}
    }
}

internal func decodeTypedValue(destination: [*] u8, dataType: maybe typeinfo, value: *const Value, depth: u64) fail
    where ends destination
{
    if not dataType or depth > TagBinTypedMaxDepth
    {
        fail SerializationError{"TagBin typed value has an invalid type or exceeds the nesting limit"}
    }

    let resolved = Reflection.resolveAliases(dataType)
    let type     = Reflection.enumUnderlyingType(resolved)
    if type.kind == .Native
    {
        try decodeTypedNative(destination, type, value)
        catch tagBinCheckEnum(resolved, destination) as e
        {
            // The caller keeps its storage after a failure: it cannot hold a number that no member is worth.
            Memory.defaultInit(destination, resolved)
            fail e
        }

        return
    }

    try tagBinCheckCustomSerializer(type)
    if type == Core.String
    {
        deref cast(*String, destination) = try value.asText()
        return
    }

    let elementType = Reflection.dynamicArrayElementType(type)
    if Reflection.isStaticArray(type)
    {
        try decodeTypedStaticArray(destination, assume cast(*const Swag.TypeInfoArray, type), value, depth)
    }
    else if elementType
    {
        try decodeTypedDynamicArray(destination, elementType, value, depth)
    }
    else if Reflection.isTuple(type)
    {
        try decodeTypedTuple(destination, assume cast(*const Swag.TypeInfoStruct, type), value, depth)
    }
    else if Reflection.isStruct(type)
    {
        let structType = assume cast(*const Swag.TypeInfoStruct, type)
        if isTagBinTaggedUnion(type)
        {
            try decodeTaggedUnion(destination, structType, value, depth)
        }
        else
        {
            try decodeTypedRecord(destination, structType, value, depth)
        }
    }
    else
    {
        fail SerializationError{Errors.mkString(Format.toString("TagBin does not support type [[%]]", type.name))}
    }
}

private func decodeTypedNative(destination: [*] u8, type: typeinfo, value: *const Value) fail
{
    let native = assume cast(*const Swag.TypeInfoNative, type)
    switch native.nativeKind
    {
    case .Bool:
        deref cast(*bool, destination) = try value.asBool()

    case .U8:
        deref cast(*u8, destination) = try narrow!{u8}(try value.asU64())

    case .U16:
        deref cast(*u16, destination) = try narrow!{u16}(try value.asU64())

    case .U32:
        deref cast(*u32, destination) = try narrow!{u32}(try value.asU64())

    case .U64:
        deref cast(*u64, destination) = try value.asU64()

    case .S8:
        deref cast(*s8, destination) = try narrow!{s8}(try value.asS64())

    case .S16:
        deref cast(*s16, destination) = try narrow!{s16}(try value.asS64())

    case .S32:
        deref cast(*s32, destination) = try narrow!{s32}(try value.asS64())

    case .S64:
        deref cast(*s64, destination) = try value.asS64()

    case .F32:
        deref cast(*f32, destination) = try value.asF32()

    case .F64:
        deref cast(*f64, destination) = try value.asF64()

    case .Rune:
        let scalar = cast(rune, try narrow!{u32}(try value.asU64()))
        if not Utf8.isValidRune(scalar)
        {
            fail SerializationError{"TagBin rune is not a Unicode scalar value"}
        }

        deref cast(*rune, destination) = scalar

    case .String:

        // A record field with a sidecar owner does not come here.
        if value.valueKind() != .Null or not (type.flags & .Nullable)
        {
            fail SerializationError{"TagBin borrowed string decode requires a TagBinUnknownFields owner sidecar"}
        }

        deref cast(*maybe string, destination) = null

    default:
        fail SerializationError{Errors.mkString(Format.toString("TagBin does not support native type [[%]]", type.name))}
    }
}

private func decodeTypedStaticArray(destination: [*] u8, type: *const Swag.TypeInfoArray, value: *const Value, depth: u64) fail
{
    try requireTagBinSequenceElement(type.pointedType)
    let elementType = type.pointedType
    if elementType == #typeof(u8)
    {
        let bytes = try value.asBytes()
        if bytes.count != type.count
        {
            fail SerializationError{"TagBin static byte array length does not match its schema"}
        }

        if bytes.count
        {
            Memory.copy(destination, unwrap bytes.buffer, bytes.count)
        }

        return
    }

    let items = try value.arrayItems()
    if items.count != type.count
    {
        fail SerializationError{"TagBin static array length does not match its schema"}
    }

    for ref item, index in items
    {
        try decodeTypedValue(destination + index * elementType.sizeof, elementType, item, depth + 1)
    }
}

private func decodeTypedDynamicArray(destination: [*] u8, elementType: typeinfo, value: *const Value, depth: u64) fail
{
    try requireTagBinSequenceElement(elementType)
    if elementType == #typeof(u8)
    {
        deref cast(*Array!{u8}, destination) = try value.asBytes()
        return
    }

    let items = try value.arrayItems()
    if not Reflection.canDefaultInit(elementType)
    {
        fail SerializationError{"TagBin dynamic array element type cannot be default-initialized"}
    }

    Reflection.clearDynamicArray(destination, elementType)
    for ref item in items
    {
        let slot = Reflection.appendDynamicArrayElement(destination, elementType, true)
        try decodeTypedValue(cast([*] u8, slot), elementType, item, depth + 1)
    }
}

private func decodeTypedTuple(destination: [*] u8, type: *const Swag.TypeInfoStruct, value: *const Value, depth: u64) fail
{
    let items = try value.arrayItems()
    if items.count != type.fields.count
    {
        fail SerializationError{"TagBin tuple length does not match its schema"}
    }

    for field, index in type.fields
    {
        try decodeTypedValue(destination + field.offset, field.pointedType(), ref items[index], depth + 1)
    }
}

// Finds a field in a decoded record, whose fields are sorted by ID.
private func findWireField(fields: [..] const ValueField, id: u32)->maybe *const Value
{
    var low: u64
    var high = fields.count
    while low < high
    {
        let middle = low + (high - low) / 2
        if fields[middle].id < id
        {
            low = middle + 1
        }
        else
        {
            high = middle
        }
    }

    return low < fields.count and fields[low].id == id ? ref fields[low].value : null
}

// Decodes a record. Fields missing from `value` keep what the caller put in them, and the sidecar
// keeps the fields the schema does not know.
private func decodeTypedRecord(destination: [*] u8, type: *const Swag.TypeInfoStruct, value: *const Value, depth: u64) fail
{
    let wireFields = try value.recordFields()
    if try value.getTypeId() != try validateTagBinSchema(type)
    {
        fail SerializationError{"TagBin record type ID does not match the requested struct"}
    }

    let sidecarField = tagBinUnknownFieldsField(type)
    let sidecar      = sidecarField ?
                       cast(*Array!{Serialization.UnknownField}, destination + sidecarField.offset) : null
    if sidecar
    {
        dropUnknownFields(sidecar)
    }

    var knownIds: HashSet!{u32}
    for field in type.fields where isTagBinField(field)
    {
        let fieldId = try tagBinFieldId(field)
        knownIds.add(fieldId)
        let fieldValue = findWireField(wireFields, fieldId)
        if not fieldValue
        {
            continue
        }

        let fieldType = Reflection.resolveAliases(unwrap field.pointedType())
        if not tagBinIsBorrowedString(fieldType)
        {
            try decodeTypedValue(destination + field.offset, fieldType, fieldValue, depth + 1)
        }
        else if fieldType.flags & .Nullable and fieldValue.valueKind() == .Null
        {
            try storeBorrowedText(destination + field.offset, sidecar, fieldId, null)
        }
        else
        {
            let text = cast(string, try fieldValue.textBytes())
            try storeBorrowedText(destination + field.offset, sidecar, fieldId, text)
        }
    }

    if sidecar
    {
        for ref entry in wireFields where not knownIds.contains(entry.id)
        {
            sidecar.add({id: entry.id, value: entry.value})
        }
    }
}

// Writes `data` through its flat plan. Returns false, with nothing written, when a tuple field
// could not be converted, so the caller can report the general path's precise error.
private func encodeTypedFast(plan: *const FastRecord, data: *const void, document: *Array!{u8})->bool fail
{
    var writer: FastWriter
    deref document = try writer.encode(plan, cast([*] const u8, data))
    return not writer.fallback
}

// Encodes a reflected struct using its explicit TagBin type and field IDs.
//
// A tagged union stores its raw tag bits and only the active payload. Scalar, numeric
// enum and owned String payloads are supported. Its case labels select payloads without
// per-payload field IDs.
//
// The struct or root tagged union must declare a nonzero [[Core.Serialization.TagBinTypeId]] and each serialized record
// field must declare a unique nonzero [[Core.Serialization.TagBinFieldId]]. Borrowed strings,
// including nullable `maybe string`, are copied into the encoded value. Unsupported field types,
// invalid schemas, and values beyond TagBin limits fail with
// [[Core.Errors.SerializationError]].
public func encodeTyped(data: *const void, type: *const Swag.TypeInfoStruct)->Array!{u8} fail
    where ends any ConcatBuffer.firstBucket
{
    let fastPlan = try fastPlanFor(type)
    if fastPlan
    {
        var document: Array!{u8}
        if try encodeTypedFast(fastPlan, data, ref document)
        {
            return document
        }
    }

    discard try validateTagBinSchema(type)
    if tagBinDirectTypedCompatible(type, 0)
    {
        return try encodeTypedDirect(data, type)
    }

    var root = try encodeTypedValue(cast([*] const u8, data), type, 0)
    if isTagBinTaggedUnion(type)
    {
        var record = try Value.record(try tagBinTypeId(type), tagBinSchemaVersion(type))
        try record.addFieldMove(1, #move root)
        return try TagBin.encode(ref record)
    }

    return try TagBin.encode(ref root)
}

// Decodes known fields into a caller-initialized reflected struct.
//
// Missing fields retain their current values. Unknown fields are retained in a field marked
// [[Core.Serialization.TagBinUnknownFields]] when present. `String` fields own their decoded
// text; borrowed `string` and nullable `maybe string` fields require that sidecar to keep their text
// storage alive. A nullable field can decode `null` without an owner. The input slice is borrowed
// only for the call. A failed tagged-union case decode preserves the previous case and
// its payload. Malformed documents, schema mismatches, and unsupported values fail with
// [[Core.Errors.SerializationError]].
#[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
public func decodeTyped(bytes: [..] const u8, destination: *void, type: *const Swag.TypeInfoStruct) fail
    where ends destination
    where ends any Array!{UnknownField}
{
    let fastPlan = try fastPlanFor(type)
    if fastPlan
    {
        var reader = FastReader{input: bytes}
        try reader.decode(fastPlan, cast([*]u8, destination))
        return
    }

    discard try validateTagBinSchema(type)
    if tagBinDirectTypedCompatible(type, 0)
    {
        try decodeTypedDirect(bytes, destination, type)
        return
    }

    let root = try TagBin.decode(bytes)
    if isTagBinTaggedUnion(type)
    {
        if try root.getTypeId() != try tagBinTypeId(type)
        {
            fail SerializationError{"TagBin tagged union type ID does not match the requested schema"}
        }

        discard try root.recordFields()
        let value = root.findField(1)
        if not value or root.count() != 1
        {
            fail SerializationError{"TagBin tagged union document needs exactly one case field"}
        }

        try decodeTypedValue(cast([*] u8, destination), type, value, 0)
        return
    }

    try decodeTypedValue(cast([*] u8, destination), type, ref root, 0)
}
