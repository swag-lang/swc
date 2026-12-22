#global public
#global namespace Serialization
#global namespace TagBin

using Swag, Core.Errors

private const TagBinTypedMaxDepth = 128_u64

// Keep the bytes at a stable address when the sidecar grows or removes older owners.
internal func appendBorrowedTextOwner(sidecar: *Array!{UnknownField}, id: u32, text: string)->string
{
    let entry = sidecar.emplaceInitAddress()
    entry.id = id
    entry.ownsStringView = true
    entry.stringOwner    = String.from(text)
    entry.stringOwner.reserve(Math.max(text.count + 1, StringSmallSize + 1))
    return entry.stringOwner.toString()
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
    for field in type.fields
    {
        if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
        {
            return field
        }
    }

    return null
}

private func tagBinCheckEnum(type: maybe typeinfo, data: [*] const u8) fail
{
    if Reflection.isEnum(type) and
       not Reflection.hasAttribute(type, Serialization.EnumFlags) and
       not Reflection.hasAttribute(type, Serialization.Incomplete) and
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
    if not dataType or depth > TagBinTypedMaxDepth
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
    for field in structType.fields
    {
        if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields) or
           Reflection.hasAttribute(field, Serialization.NoSerialize) or
           Reflection.hasAttribute(field.pointedType(), Serialization.NoSerialize)
        {
            continue
        }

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

        case .Rune:
            let runeValue = cast(rune, deref cast(*const u32, data))
            if not Utf8.isValidRune(runeValue)
            {
                fail SerializationError{"TagBin rune is not a Unicode scalar value"}
            }

            return Value.fromU64(cast(u32, runeValue))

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

        case .String:
            if Reflection.isEnum(resolved)
            {
                fail SerializationError{"TagBin typed string enums are not supported yet"}
            }

            if type.flags & .Nullable
            {
                let text = deref cast(*const maybe string, data)
                if not text
                {
                    return Value.nullValue()
                }

                return try Value.fromText(text)
            }

            return try Value.fromText(deref cast(*const string, data))

        default:
            fail SerializationError{Errors.mkString(Format.toString("TagBin does not support native type [[%]]", type.name))}
        }
    }

    if Reflection.isStruct(type) and
       not Reflection.isTuple(type) and
       Swag.makeInterface(null, type, Serialization.ISerialize) != null
    {
        fail UnsupportedFormatError{"TagBin typed Value fallback does not support custom ISerialize implementations"}
    }

    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, type)
        if arrayType.pointedType == #typeof(u8)
        {
            return Value.fromBytes(Swag.makeSlice(data, arrayType.count))
        }

        if tagBinIsBorrowedString(arrayType.pointedType)
        {
            fail SerializationError{"TagBin borrowed string arrays are unsupported; use Array!{Core.String}"}
        }

        var result   = Value.array()
        var itemData = data
        for arrayType.count
        {
            var item = try encodeTypedValue(itemData, arrayType.pointedType, depth + 1)
            try result.appendMove(#move item)
            itemData += arrayType.pointedType.sizeof
        }

        return result
    }

    if Reflection.isStruct(type)
    {
        if type == Core.String
        {
            let text = cast(*const String, data).toString()
            return try Value.fromText(text)
        }

        let elementType = Reflection.dynamicArrayElementType(type)
        if elementType
        {
            let array = cast(*const Array!{u8}, data)
            if elementType == #typeof(u8)
            {
                return Value.fromBytes(array.toSlice())
            }

            if tagBinIsBorrowedString(elementType)
            {
                fail SerializationError{"TagBin borrowed string arrays are unsupported; use Array!{Core.String}"}
            }

            var result = Value.array()
            if array.count
            {
                var itemData = assume cast([*] const u8, array.buffer)
                for array.count
                {
                    var item = try encodeTypedValue(itemData, elementType, depth + 1)
                    try result.appendMove(#move item)
                    itemData += elementType.sizeof
                }
            }

            return result
        }

        if Reflection.isTuple(type)
        {
            let tupleType = assume cast(*const Swag.TypeInfoStruct, type)
            var result    = Value.array()
            for field in tupleType.fields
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

        let structType = assume cast(*const Swag.TypeInfoStruct, type)
        let typeId     = try validateTagBinSchema(structType)
        var result     = try Value.record(typeId, tagBinSchemaVersion(structType))
        for field in structType.fields
        {
            if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
            {
                continue
            }

            if Reflection.hasAttribute(field, Serialization.NoSerialize) or
               Reflection.hasAttribute(field.pointedType(), Serialization.NoSerialize)
            {
                continue
            }

            let fieldId    = try tagBinFieldId(field)
            let fieldData  = data + field.offset
            var fieldValue = try encodeTypedValue(fieldData, field.pointedType(), depth + 1)
            expect result.addFieldMove(fieldId, #move fieldValue)
        }

        let sidecarField = tagBinUnknownFieldsField(structType)
        if sidecarField
        {
            let sidecar = cast(*const Array!{Serialization.UnknownField}, data + sidecarField.offset)
            for ref unknown in sidecar.toSlice()
            {
                if unknown.ownsStringView
                {
                    continue
                }

                if result.hasField(unknown.id)
                {
                    fail SerializationError{"TagBin unknown field ID collides with a known field"}
                }

                expect result.addField(unknown.id, unknown.value)
            }
        }

        return result
    }

    fail SerializationError{Errors.mkString(Format.toString("TagBin does not support type [[%]]", type.name))}
}

internal func decodeTypedValue(destination: [*] u8, dataType: maybe typeinfo, value: *const Value, depth: u64) fail
{
    if not dataType or depth > TagBinTypedMaxDepth
    {
        fail SerializationError{"TagBin typed value has an invalid type or exceeds the nesting limit"}
    }

    let resolved = Reflection.resolveAliases(dataType)
    let type     = Reflection.enumUnderlyingType(resolved)
    if type.kind == .Native
    {
        let native = assume cast(*const Swag.TypeInfoNative, type)
        switch native.nativeKind
        {
        case .Bool:
            deref cast(*bool, destination) = try value.asBool()

        case .U8:
            let decoded = try value.asU64()
            if decoded > Swag.U8.Max
            {
                fail SerializationError{"TagBin unsigned value does not fit u8"}
            }

            deref cast(*u8, destination) = cast(u8, decoded)

        case .U16:
            let decoded = try value.asU64()
            if decoded > Swag.U16.Max
            {
                fail SerializationError{"TagBin unsigned value does not fit u16"}
            }

            deref cast(*u16, destination) = cast(u16, decoded)

        case .U32:
            let decoded = try value.asU64()
            if decoded > Swag.U32.Max
            {
                fail SerializationError{"TagBin unsigned value does not fit u32"}
            }

            deref cast(*u32, destination) = cast(u32, decoded)

        case .Rune:
            let decoded = try value.asU64()
            if decoded > Swag.U32.Max
            {
                fail SerializationError{"TagBin rune value does not fit u32"}
            }

            let runeValue = cast(rune, cast(u32, decoded))
            if not Utf8.isValidRune(runeValue)
            {
                fail SerializationError{"TagBin rune is not a Unicode scalar value"}
            }

            deref cast(*rune, destination) = runeValue

        case .U64:
            deref cast(*u64, destination) = try value.asU64()

        case .S8:
            let decoded = try value.asS64()
            if decoded < Swag.S8.Min or decoded > Swag.S8.Max
            {
                fail SerializationError{"TagBin signed value does not fit s8"}
            }

            deref cast(*s8, destination) = cast(s8, decoded)

        case .S16:
            let decoded = try value.asS64()
            if decoded < Swag.S16.Min or decoded > Swag.S16.Max
            {
                fail SerializationError{"TagBin signed value does not fit s16"}
            }

            deref cast(*s16, destination) = cast(s16, decoded)

        case .S32:
            let decoded = try value.asS64()
            if decoded < Swag.S32.Min or decoded > Swag.S32.Max
            {
                fail SerializationError{"TagBin signed value does not fit s32"}
            }

            deref cast(*s32, destination) = cast(s32, decoded)

        case .S64:
            deref cast(*s64, destination) = try value.asS64()

        case .F32:
            deref cast(*f32, destination) = try value.asF32()

        case .F64:
            deref cast(*f64, destination) = try value.asF64()

        case .String:
            if type.flags & .Nullable
            {
                if value.valueKind() == .Null
                {
                    deref cast(*maybe string, destination) = null
                    return
                }

                fail SerializationError{"TagBin nullable borrowed string decode requires a TagBinUnknownFields owner sidecar"}
            }

            fail SerializationError{"TagBin borrowed string decode requires a TagBinUnknownFields owner sidecar"}

        default:
            fail SerializationError{Errors.mkString(Format.toString("TagBin does not support native type [[%]]", type.name))}
        }

        try tagBinCheckEnum(resolved, destination)
        return
    }

    if Reflection.isStruct(type) and
       not Reflection.isTuple(type) and
       Swag.makeInterface(null, type, Serialization.ISerialize) != null
    {
        fail UnsupportedFormatError{"TagBin typed Value fallback does not support custom ISerialize implementations"}
    }

    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, type)
        if arrayType.pointedType == #typeof(u8)
        {
            if value.valueKind() != .Bytes
            {
                fail SerializationError{"TagBin static byte array has a non-byte-string value"}
            }

            let bytes = try value.asBytes()
            if bytes.count != arrayType.count
            {
                fail SerializationError{"TagBin static byte array length does not match its schema"}
            }

            if bytes.count
            {
                Memory.copy(destination, unwrap bytes.buffer, bytes.count)
            }

            return
        }

        if value.valueKind() != .Array
        {
            fail SerializationError{"TagBin array field has a non-array value"}
        }

        if value.count() != arrayType.count
        {
            fail SerializationError{"TagBin static array length does not match its schema"}
        }

        var itemData = destination
        let items    = try value.arrayItems()
        for index in arrayType.count
        {
            try decodeTypedValue(itemData, arrayType.pointedType, ref items[index], depth + 1)
            itemData += arrayType.pointedType.sizeof
        }

        return
    }

    if Reflection.isStruct(type)
    {
        if type == Core.String
        {
            var decoded = try value.asText()
            let text    = cast(*String, destination)
            Swag.drop(text, 1)
            deref text = #nodrop #move decoded
            return
        }

        let elementType = Reflection.dynamicArrayElementType(type)
        if elementType
        {
            if elementType == #typeof(u8)
            {
                if value.valueKind() != .Bytes
                {
                    fail SerializationError{"TagBin byte array field has a non-byte-string value"}
                }

                let bytes = try value.asBytes()
                Reflection.clearDynamicArray(destination, elementType)
                let array = cast(*Array!{u8}, destination)
                array.add(bytes.toSlice())
                return
            }

            if value.valueKind() != .Array
            {
                fail SerializationError{"TagBin dynamic array field has a non-array value"}
            }

            if not Reflection.canDefaultInit(elementType)
            {
                fail SerializationError{"TagBin dynamic array element type cannot be default-initialized"}
            }

            Reflection.clearDynamicArray(destination, elementType)
            let items = try value.arrayItems()
            for index in value.count()
            {
                let slot = Reflection.appendDynamicArrayElement(destination, elementType, true)
                try decodeTypedValue(cast([*] u8, slot), elementType, ref items[index], depth + 1)
            }

            return
        }

        if Reflection.isTuple(type)
        {
            if value.valueKind() != .Array
            {
                fail SerializationError{"TagBin tuple field has a non-array value"}
            }

            let tupleType = assume cast(*const Swag.TypeInfoStruct, type)
            if value.count() != tupleType.fields.count
            {
                fail SerializationError{"TagBin tuple length does not match its schema"}
            }

            let items = try value.arrayItems()
            for field, index in tupleType.fields
            {
                try decodeTypedValue(destination + field.offset, field.pointedType(), ref items[index], depth + 1)
            }

            return
        }

        if value.valueKind() != .Record
        {
            fail SerializationError{"TagBin struct field has a non-record value"}
        }

        let structType     = assume cast(*const Swag.TypeInfoStruct, type)
        let expectedTypeId = try validateTagBinSchema(structType)
        if try value.getTypeId() != expectedTypeId
        {
            fail SerializationError{"TagBin record type ID does not match the requested struct"}
        }

        let wireFields = try value.recordFields()

        let sidecarField = tagBinUnknownFieldsField(structType)
        let sidecar      = sidecarField ?
                           cast(*Array!{Serialization.UnknownField}, destination + sidecarField.offset) : null

        // Remove prior unknown fields before replacing them with this document's unknowns.
        // Keep string owners so any borrowed field views that are absent in this document stay valid.
        if sidecar
        {
            var index = 0_u64
            while index < sidecar.count
            {
                let existing = sidecar.opIndexPtr(index)
                if not existing.ownsStringView
                {
                    sidecar.removeAtOrdered(index)
                    continue
                }

                index += 1
            }
        }

        // Missing fields keep caller-initialized defaults. Unknown wire fields can be retained
        // by the optional sidecar instead of being discarded.
        for field in structType.fields
        {
            if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
            {
                continue
            }

            if Reflection.hasAttribute(field, Serialization.NoSerialize) or
               Reflection.hasAttribute(field.pointedType(), Serialization.NoSerialize)
            {
                continue
            }

            let fieldId = try tagBinFieldId(field)
            var lower   = 0_u64
            var upper   = wireFields.count
            var fieldValue: maybe *const Value
            while lower < upper
            {
                let middle = lower + (upper - lower) / 2
                if wireFields[middle].id < fieldId
                {
                    lower = middle + 1
                }
                else
                {
                    upper = middle
                }
            }

            if lower < wireFields.count and wireFields[lower].id == fieldId
            {
                fieldValue = ref wireFields[lower].value
            }

            if not fieldValue
            {
                continue
            }

            let fieldType = Reflection.resolveAliases(unwrap field.pointedType())
            if Reflection.isString(fieldType) and not Reflection.isEnum(fieldType)
            {
                if fieldType.flags & .Nullable and fieldValue.valueKind() == .Null
                {
                    deref cast(*maybe string, destination + field.offset) = null
                    if sidecar
                    {
                        var ownerIndex = 0_u64
                        while ownerIndex < sidecar.count
                        {
                            let oldOwner = sidecar.opIndexPtr(ownerIndex)
                            if oldOwner.id == fieldId and oldOwner.ownsStringView
                            {
                                sidecar.removeAtOrdered(ownerIndex)
                            }
                            else
                            {
                                ownerIndex += 1
                            }
                        }
                    }

                    continue
                }

                if not sidecar
                {
                    fail SerializationError{"TagBin borrowed string field needs a TagBinUnknownFields sidecar"}
                }

                let bytes = try fieldValue.textBytes()
                let text  = appendBorrowedTextOwner(sidecar, fieldId, cast(string, bytes))
                if fieldType.flags & .Nullable
                {
                    deref cast(*maybe string, destination + field.offset) = text
                }
                else
                {
                    deref cast(*string, destination + field.offset) = text
                }

                // The new owner is last. Remove only earlier owners for this field after the
                // destination view points at the replacement; owners for absent fields stay alive.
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

                continue
            }

            try decodeTypedValue(destination + field.offset, field.pointedType(), fieldValue, depth + 1)
        }

        if sidecar
        {
            for entry in wireFields
            {
                var known = false
                for field in structType.fields
                {
                    if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields) or
                       Reflection.hasAttribute(field, Serialization.NoSerialize) or
                       Reflection.hasAttribute(field.pointedType(), Serialization.NoSerialize)
                    {
                        continue
                    }

                    if try tagBinFieldId(field) == entry.id
                    {
                        known = true
                        break
                    }
                }

                if not known
                {
                    sidecar.add({id: entry.id, value: entry.value})
                }
            }
        }

        return
    }

    fail SerializationError{Errors.mkString(Format.toString("TagBin does not support type [[%]]", type.name))}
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
// The struct must declare a nonzero [[Core.Serialization.TagBinTypeId]] and each serialized
// field must declare a unique nonzero [[Core.Serialization.TagBinFieldId]]. Borrowed strings,
// including nullable `maybe string`, are copied into the encoded value. Unsupported field types,
// invalid schemas, and values beyond TagBin limits fail with
// [[Core.Errors.SerializationError]].
public func encodeTyped(data: *const void, type: *const Swag.TypeInfoStruct)->Array!{u8} fail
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

    let root = try encodeTypedValue(cast([*] const u8, data), type, 0)
    return try TagBin.encode(ref root)
}

// Decodes known fields into a caller-initialized reflected struct.
//
// Missing fields retain their current values. Unknown fields are retained in a field marked
// [[Core.Serialization.TagBinUnknownFields]] when present. `String` fields own their decoded
// text; borrowed `string` and nullable `maybe string` fields require that sidecar to keep their text
// storage alive. A nullable field can decode `null` without an owner. The input slice is borrowed
// only for the call. Malformed documents, schema mismatches, and unsupported values fail with
// [[Core.Errors.SerializationError]].
public func decodeTyped(bytes: [..] const u8, destination: *void, type: *const Swag.TypeInfoStruct) fail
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
    try decodeTypedValue(cast([*] u8, destination), type, ref root, 0)
}
