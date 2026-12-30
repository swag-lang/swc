#global namespace Serialization.TagBin

using Core.Errors

// Bootstrap compilers can provide an older runtime reflection surface.
internal func isTagBinTaggedUnion(type: typeinfo)->bool
{
    #static if #defined(Swag.TypeUnionInfo)
    {
        return Reflection.resolveAliases(type).flags & .TaggedUnion != 0
    }
    else
    {
        discard type
        return false
    }
}

// The erased sequence decoders cannot default-initialize a new tagged union element.
internal func requireTagBinSequenceElement(type: typeinfo) fail
{
    if isTagBinTaggedUnion(type)
    {
        fail UnsupportedFormatError{"TagBin sequences of tagged unions are unsupported; use a record field instead"}
    }
}

#static if #defined(Swag.TypeUnionInfo)
{
    private func tagInfo(type: *const Swag.TypeInfoStruct)->*const Swag.TypeUnionInfo fail
    {
        let info = type.unionInfo()
        if not info or info.tag.sizeof != 1 and info.tag.sizeof != 2 and info.tag.sizeof != 4 and info.tag.sizeof != 8
        {
            fail SerializationError{"TagBin needs reflection for a tagged union and its integer tag"}
        }

        return info
    }

    private func tagBits(address: *const void, size: u32)->u64
    {
        switch size
        {
        case 1:  return deref cast(*const u8, address)
        case 2:  return deref cast(*const u16, address)
        case 4:  return deref cast(*const u32, address)
        default: return deref cast(*const u64, address)
        }
    }

    private func storeTag(address: *void, size: u32, bits: u64)
    {
        switch size
        {
        case 1:  deref cast(*u8, address)  = cast(u8, bits)
        case 2:  deref cast(*u16, address) = cast(u16, bits)
        case 4:  deref cast(*u32, address) = cast(u32, bits)
        default: deref cast(*u64, address) = bits
        }
    }

    // A name in the enum is required even if its underlying type allows other bits.
    private func caseField(type: *const Swag.TypeInfoStruct, info: *const Swag.TypeUnionInfo, bits: u64)->maybe *const Swag.TypeField fail
    {
        var named = false
        for ref member in info.tag.values where member.value
        {
            if tagBits(member.value, info.tag.sizeof) == bits
            {
                named = true
                break
            }
        }

        if not named
        {
            fail SerializationError{"TagBin tagged union tag is not declared by its enum"}
        }

        for ref entry in info.cases where entry.bits == bits
        {
            let field = ref type.fields![entry.fieldIndex]
            if not isTagBinField(field)
            {
                fail SerializationError{"TagBin tagged union payload is excluded from serialization"}
            }

            return field
        }

        #static if #defined(Swag.TypeInfoFlags.CompleteUnionCases)
        {
            if type.flags & .CompleteUnionCases
            {
                return null
            }
        }

        fail SerializationError{"TagBin cannot tell whether this tagged union case has an unreflected payload"}
    }

    // These payloads can be staged independently in correctly aligned storage and moved
    // without borrowing from the source document or guessing a reflected type's alignment.
    private func payloadType(field: *const Swag.TypeField)->typeinfo fail
    {
        let type = Reflection.resolveAliases(unwrap field.pointedType())
        if type == String
        {
            return type
        }

        let native = Reflection.enumUnderlyingType(type)
        if native.kind == .Native and not (native.flags & .Nullable)
        {
            switch (assume cast(*const Swag.TypeInfoNative, native)).nativeKind
            {
            case .Bool, .U8, .U16, .U32, .Rune, .U64, .S8, .S16, .S32, .S64, .F32, .F64:
                return type
            default:
                break
            }
        }

        fail SerializationError{"TagBin tagged union payload must be a scalar, a numeric enum, or Core.String"}
    }

    // A tagged union is an array containing its unsigned raw tag bits, followed by
    // exactly one value when the active tag selects a payload.
    internal func encodeTaggedUnion(data: [*] const u8, type: *const Swag.TypeInfoStruct, depth: u64)->Value fail
    {
        let info  = try tagInfo(type)
        let bits  = tagBits(data, info.tag.sizeof)
        let field = try caseField(type, info, bits)

        var result = Value.array()
        try result.append(Value.fromU64(bits))
        if field
        {
            let concrete = try payloadType(field)
            var payload = try encodeTypedValue(data + field.offset, concrete, depth + 1)
            try result.appendMove(#move payload)
        }

        return result
    }

    internal func decodeTaggedUnion(data: [*] u8, type: *const Swag.TypeInfoStruct, value: *const Value, depth: u64) fail
        where ends data
    {
        let items = try value.arrayItems()
        if not items.count or items.count > 2
        {
            fail SerializationError{"TagBin tagged union needs a tag and at most one payload"}
        }

        let info  = try tagInfo(type)
        let bits  = try items[0].asU64()
        let field = try caseField(type, info, bits)
        if (items.count == 2) != (field != null)
        {
            fail SerializationError{"TagBin tagged union payload does not match the tag"}
        }

        // Do not run a union's drop hook for an invalid current tag. No subsequent
        // validation or fallible decode can happen after that hook has run.
        discard try caseField(type, info, tagBits(data, info.tag.sizeof))

        if not field
        {
            Memory.dropType(data, type)
            storeTag(data, info.tag.sizeof, bits)
            return
        }

        let concrete = try payloadType(field)
        let target   = data + field.offset
        if concrete == String
        {
            var staged = try items[1].asText()
            Memory.dropType(data, type)
            deref cast(*String, target) = #nodrop #move staged
        }
        else
        {
            var staged: u64
            try decodeTypedValue(cast([*] u8, ref staged), concrete, ref items[1], depth + 1)
            Memory.dropType(data, type)
            Memory.copy(target, ref staged, concrete.sizeof)
        }

        storeTag(data, info.tag.sizeof, bits)
    }
}
else
{
    internal func encodeTaggedUnion(data: [*] const u8, type: *const Swag.TypeInfoStruct, depth: u64)->Value fail
    {
        discard data, type, depth
        fail UnsupportedFormatError{"TagBin tagged union reflection is unavailable"}
    }

    internal func decodeTaggedUnion(data: [*] u8, type: *const Swag.TypeInfoStruct, value: *const Value, depth: u64) fail
        where ends data
    {
        discard data, type, value, depth
        fail UnsupportedFormatError{"TagBin tagged union reflection is unavailable"}
    }
}
