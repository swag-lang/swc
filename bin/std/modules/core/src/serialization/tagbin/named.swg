#global namespace Serialization.TagBin

using Core.Errors

private const NamedVersion = 1_u32

// Replaces a reflected value in the named profile when the callback returns true.
// The callback borrows `data` and writes the replacement to `value`.
public alias NamedValueEncoder = func||(data: *const void, type: typeinfo, value: *Value)->bool fail

// Restores a substituted named value when the callback returns true.
// The callback borrows `value` and writes to caller-initialized storage at `data`.
public alias NamedValueDecoder = func||(data: *void, type: typeinfo, value: *const Value)->bool fail

// Encodes one named value in a TagBin record with `schema` as its type ID.
//
// Fields use the reflected serialization keys. Interface objects use their registered TypeKey.
// Keep the schema ID and persisted keys stable across compatible changes.
public func encodeNamed(data: *const void, type: typeinfo, schema: Guid128)->Array!{u8} fail
{
    return try encodeNamed(data, type, schema, null)
}

// Encodes a named record with an optional replacement callback for its reflected values.
public func encodeNamed(data: *const void, type: typeinfo, schema: Guid128, substitute: maybe NamedValueEncoder)->Array!{u8} fail
{
    var record = try Value.record(schema, NamedVersion)
    var value  = try encodeNamedValue(cast([*] const u8, data), type, 0, substitute)
    try record.addFieldMove(1, #move value)
    return try encode(ref record)
}

// Decodes the named profile into caller-initialized storage of `type`.
//
// The caller owns any decoded interface objects. A failed read can mutate the destination.
public func decodeNamed(bytes: [..] const u8, data: *void, type: typeinfo, schema: Guid128) fail
{
    try decodeNamed(bytes, data, type, schema, null)
}

// Decodes a named record with an optional callback for restoring substituted values.
public func decodeNamed(bytes: [..] const u8, data: *void, type: typeinfo, schema: Guid128, substitute: maybe NamedValueDecoder) fail
{
    var record = try decode(bytes)
    if try record.getTypeId() != schema or try record.getSchemaVersion() != NamedVersion
    {
        fail SerializationError{"TagBin named record has a different schema"}
    }

    let value = record.findField(1)
    if not value or record.count() != 1
    {
        fail SerializationError{"TagBin named record is missing its value"}
    }

    try decodeNamedValue(cast([*] u8, data), type, value, substitute)
}

internal func encodeNamedValue(data: [*] const u8, dataType: typeinfo, depth: u64, substitute: maybe NamedValueEncoder = null)->Value fail
{
    if depth > MaxDepth
    {
        fail SerializationError{"TagBin named value exceeds the nesting limit"}
    }

    let type = Reflection.resolveAliases(dataType)
    if substitute
    {
        var value: Value
        if try substitute(data, type, ref value)
        {
            return value
        }
    }

    if Reflection.isInterface(type)
    {
        let itf = cast(*const Swag.Interface, data)
        if not itf.itable
        {
            return Value.nullValue()
        }

        let concrete = cast(maybe *const Swag.TypeInfo, deref itf.itable)
        let key      = wireTypeKey(concrete)
        if not key.count or not itf.obj
        {
            fail SerializationError{"TagBin named interface needs a registered type key and an object"}
        }

        if Reflection.typeFromKey(key) != concrete
        {
            fail SerializationError{"TagBin named interface key does not resolve to one registered type"}
        }

        var result = Value.array()
        try result.append(try Value.fromText(key))
        var object = try encodeNamedValue(cast([*] const u8, itf.obj), unwrap concrete, depth + 1, substitute)
        try result.appendMove(#move object)
        return result
    }

    let arrayType = Reflection.isStaticArray(type) ? assume cast(*const Swag.TypeInfoArray, type) : null
    let arrayItem = Reflection.dynamicArrayElementType(type)
    let itemType  = arrayType ? arrayType.pointedType : arrayItem
    if itemType
    {
        let array = cast(*const Array!{u8}, data)
        let count = arrayType ? arrayType.count : array.count
        if itemType == u8
        {
            if count > MaxValueBytes
            {
                fail SerializationError{"TagBin named byte array exceeds the value limit"}
            }

            return try encodeTypedValue(data, dataType, depth)
        }

        var result = Value.array()
        if count
        {
            let items = arrayType ? data : cast([*] const u8, unwrap array.buffer)
            for index in count
            {
                var item = try encodeNamedValue(items + index * itemType.sizeof, itemType, depth + 1, substitute)
                try result.appendMove(#move item)
            }
        }

        return result
    }

    if not itemType and Reflection.isStruct(type) and type != String
    {
        // DateTime's custom codec only handles textual formats.
        if type != Time.DateTime and Swag.makeInterface(null, type, Serialization.ISerialize) != null
        {
            fail SerializationError{"TagBin named records do not support custom serialization"}
        }

        let structure = assume cast(*const Swag.TypeInfoStruct, type)
        var result    = Value.map()
        for field in structure.fields where not namedFieldSkipped(field)
        {
            var key   = try Value.fromText(wireFieldKey(field))
            var value = try encodeNamedValue(data + field.offset, unwrap field.pointedType(), depth + 1, substitute)
            try result.addEntryMove(#move key, #move value)
        }

        return result
    }

    return try encodeTypedValue(data, dataType, depth)
}

private struct NamedInterfaceAllocation
{
    slot:   *Swag.Interface
    object: *u8
    type:   typeinfo
}

internal func decodeNamedValue(data: [*] u8, type: typeinfo, value: *const Value, substitute: maybe NamedValueDecoder = null) fail
{
    var allocations: Array!{NamedInterfaceAllocation}
    defer #fail
    {
        for index in allocations.count
        {
            let entry = allocations[allocations.count - 1 - index]
            deref entry.slot = {}
            Memory.delete(entry.object, entry.type)
        }
    }

    try restoreNamedValue(data, type, value, ref allocations, 0, substitute)
}

private func restoreNamedValue(data: [*] u8,
                               dataType: typeinfo,
                               value: *const Value,
                               allocations: *Array!{NamedInterfaceAllocation},
                               depth: u64,
                               substitute: maybe NamedValueDecoder) fail
{
    if depth > MaxDepth
    {
        fail SerializationError{"TagBin named value exceeds the nesting limit"}
    }

    let type = Reflection.resolveAliases(dataType)
    if substitute and (try substitute(data, type, value))
    {
        return
    }

    if Reflection.isInterface(type)
    {
        let slot = cast(*Swag.Interface, data)
        if slot.itable
        {
            fail SerializationError{"TagBin named interface destination must be empty"}
        }

        if value.valueKind() == .Null
        {
            if not (type.flags & .Nullable)
            {
                fail SerializationError{"TagBin named interface cannot be null"}
            }

            return
        }

        let items = try value.arrayItems()
        if items.count != 2
        {
            fail SerializationError{"TagBin named interface needs a type key and an object"}
        }

        let key      = try items[0].asText()
        let concrete = Reflection.typeFromKey(key)
        if not concrete or not Reflection.hasInterface(concrete, type)
        {
            fail SerializationError{"TagBin named interface type does not match the destination"}
        }

        let object = Memory.new(concrete)
        allocations.add({slot, object, concrete})
        try restoreNamedValue(object, concrete, ref items[1], allocations, depth + 1, substitute)
        slot.itable = Swag.tableOf(concrete, type)
        slot.obj    = object
        return
    }

    let arrayType = Reflection.isStaticArray(type) ? assume cast(*const Swag.TypeInfoArray, type) : null
    let arrayItem = Reflection.dynamicArrayElementType(type)
    let itemType  = arrayType ? arrayType.pointedType : arrayItem
    if itemType and itemType != u8
    {
        let items = try value.arrayItems()
        if arrayType and items.count != arrayType.count
        {
            fail SerializationError{"TagBin named array length does not match its destination"}
        }

        if arrayItem
        {
            let initialize = Reflection.canDefaultInit(itemType)
            if not initialize and not Reflection.isInterface(itemType)
            {
                fail SerializationError{"TagBin named array elements must be default-initializable"}
            }

            Reflection.clearDynamicArray(data, itemType)
            for items.count
            {
                discard Reflection.appendDynamicArrayElement(data, itemType, initialize)
            }
        }

        for ref item, index in items
        {
            let array       = cast(*Array!{u8}, data)
            let destination = arrayType ? data : unwrap array.buffer
            try restoreNamedValue(destination + index * itemType.sizeof, itemType, item, allocations, depth + 1, substitute)
        }

        return
    }

    if not itemType and Reflection.isStruct(type) and type != String
    {
        if type != Time.DateTime and Swag.makeInterface(null, type, Serialization.ISerialize) != null
        {
            fail SerializationError{"TagBin named records do not support custom serialization"}
        }

        let structure = assume cast(*const Swag.TypeInfoStruct, type)
        for field in structure.fields where not namedFieldSkipped(field)
        {
            if let item = try findNamedValue(value, wireFieldKey(field))
            {
                try restoreNamedValue(data + field.offset, unwrap field.pointedType(), item, allocations, depth + 1, substitute)
            }
        }

        return
    }

    try decodeTypedValue(data, dataType, value, depth)
}

private func namedFieldSkipped(field: *const Swag.TypeField)->bool
{
    return Reflection.hasAttribute(field, NoSerialize) or
           Reflection.hasAttribute(field.pointedType(), NoSerialize) or
           Reflection.hasAttribute(field, TagBinUnknownFields)
}

internal func findNamedValue(value: *const Value, name: string)->maybe *const Value fail
{
    for ref entry in try value.mapEntries() where try entry.key.textBytes() == cast([..] const u8, name)
    {
        return ref entry.value
    }

    return null
}
