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
// Keep the schema ID and persisted keys stable across compatible changes. `substitute` can replace
// any of the reflected values.
public func encodeNamed(data: *const void, type: typeinfo, schema: Guid128, substitute: maybe NamedValueEncoder = null)->Array!{u8} fail
{
    var record = try Value.record(schema, NamedVersion)
    var value  = try encodeNamedValue(cast([*] const u8, data), type, 0, substitute)
    try record.addFieldMove(1, #move value)
    return try encode(ref record)
}

// Decodes the named profile into caller-initialized storage of `type`.
//
// The caller owns any decoded interface objects. A failed read can mutate the destination.
// `substitute` can restore the values that an encoding callback replaced.
#[Swag.NeedsTrust("nothing says that the address shows a value of the type that the description states")]
public func decodeNamed(bytes: [..] const u8, data: *void, type: typeinfo, schema: Guid128, substitute: maybe NamedValueDecoder = null) fail
    where ends data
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
    if isTagBinTaggedUnion(type)
    {
        if substitute
        {
            fail UnsupportedFormatError{"TagBin named tagged-union cases do not support substitution"}
        }

        return try encodeTypedValue(data, type, depth)
    }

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
        return try encodeNamedInterface(cast(*const Swag.Interface, data), depth, substitute)
    }

    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, type)
        return try encodeNamedItems(data, arrayType.pointedType, arrayType.count, depth, substitute)
    }

    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType
    {
        let array = cast(*const Array!{u8}, data)
        let items = cast(maybe [*] const u8, array.buffer) orelse data
        return try encodeNamedItems(items, elementType, array.count, depth, substitute)
    }

    if Reflection.isStruct(type) and type != String
    {
        return try encodeNamedStruct(data, assume cast(*const Swag.TypeInfoStruct, type), depth, substitute)
    }

    return try encodeTypedValue(data, dataType, depth)
}

// Encodes an interface as the key of its object type and the object, or null when it is empty.
private func encodeNamedInterface(itf: *const Swag.Interface, depth: u64, substitute: maybe NamedValueEncoder)->Value fail
{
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

    if isTagBinTaggedUnion(unwrap concrete)
    {
        fail UnsupportedFormatError{"TagBin named interfaces cannot contain tagged union objects"}
    }

    var result = Value.array()
    try result.append(try Value.fromText(key))
    var object = try encodeNamedValue(cast([*] const u8, itf.obj), concrete, depth + 1, substitute)
    try result.appendMove(#move object)
    return result
}

private func encodeNamedItems(items: [*] const u8, elementType: typeinfo, count, depth: u64, substitute: maybe NamedValueEncoder)->Value fail
{
    try requireTagBinSequenceElement(elementType)
    if elementType == u8
    {
        if count > MaxValueBytes
        {
            fail SerializationError{"TagBin named byte array exceeds the value limit"}
        }

        return Value.fromBytes(Swag.makeSlice(items, count))
    }

    var result = Value.array()
    for index in count
    {
        var item = try encodeNamedValue(items + index * elementType.sizeof, elementType, depth + 1, substitute)
        try result.appendMove(#move item)
    }

    return result
}

private func encodeNamedStruct(data: [*] const u8, type: *const Swag.TypeInfoStruct, depth: u64, substitute: maybe NamedValueEncoder)->Value fail
{
    try requireReflectedStruct(type)
    var result = Value.map()
    for field in type.fields where isTagBinField(field)
    {
        var key   = try Value.fromText(wireFieldKey(field))
        var value = try encodeNamedValue(data + field.offset, unwrap field.pointedType(), depth + 1, substitute)
        try result.addEntryMove(#move key, #move value)
    }

    return result
}

// Rejects a type that serializes itself, except DateTime, whose custom codec only handles textual
// formats.
private func requireReflectedStruct(type: *const Swag.TypeInfoStruct) fail
{
    if type != Time.DateTime and Swag.makeInterface(null, type, ISerialize) != null
    {
        fail SerializationError{"TagBin named records do not support custom serialization"}
    }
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
                               dataType:    typeinfo,
                               value:       *const Value,
                               allocations: *Array!{NamedInterfaceAllocation},
                               depth:       u64,
                               substitute:  maybe NamedValueDecoder) fail
{
    if depth > MaxDepth
    {
        fail SerializationError{"TagBin named value exceeds the nesting limit"}
    }

    let type = Reflection.resolveAliases(dataType)
    if isTagBinTaggedUnion(type)
    {
        if substitute
        {
            fail UnsupportedFormatError{"TagBin named tagged-union cases do not support substitution"}
        }

        try decodeTypedValue(data, type, value, depth)
        return
    }

    if substitute and (try substitute(data, type, value))
    {
        return
    }

    if Reflection.isInterface(type)
    {
        try restoreNamedInterface(cast(*Swag.Interface, data), type, value, allocations, depth, substitute)
        return
    }

    // Byte arrays travel as one byte string.
    let elementType = Reflection.dynamicArrayElementType(type)
    if elementType and elementType != u8
    {
        try requireTagBinSequenceElement(elementType)
        let items = try value.arrayItems()
        try resizeNamedArray(data, elementType, items.count)
        if items.count
        {
            let destination = unwrap cast(*Array!{u8}, data).buffer
            try restoreNamedItems(destination, elementType, items, allocations, depth, substitute)
        }

        return
    }

    if Reflection.isStaticArray(type)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, type)
        if arrayType.pointedType != u8
        {
            try requireTagBinSequenceElement(arrayType.pointedType)
            let items = try value.arrayItems()
            if items.count != arrayType.count
            {
                fail SerializationError{"TagBin named array length does not match its destination"}
            }

            try restoreNamedItems(data, arrayType.pointedType, items, allocations, depth, substitute)
            return
        }
    }

    if not elementType and Reflection.isStruct(type) and type != String
    {
        let structType = assume cast(*const Swag.TypeInfoStruct, type)
        try requireReflectedStruct(structType)
        for field in structType.fields where isTagBinField(field)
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

private func restoreNamedInterface(slot: *Swag.Interface,
                                   type:        typeinfo,
                                   value:       *const Value,
                                   allocations: *Array!{NamedInterfaceAllocation},
                                   depth:       u64,
                                   substitute:  maybe NamedValueDecoder) fail
{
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

    if isTagBinTaggedUnion(concrete)
    {
        fail UnsupportedFormatError{"TagBin named interfaces cannot contain tagged union objects"}
    }

    let object = Memory.new(concrete)
    allocations.add({slot, object, concrete})
    try restoreNamedValue(object, concrete, ref items[1], allocations, depth + 1, substitute)
    slot.itable = Swag.tableOf(concrete, type)
    slot.obj    = object
}

private func restoreNamedItems(destination: [*] u8,
                               elementType: typeinfo,
                               items:       [..] const Value,
                               allocations: *Array!{NamedInterfaceAllocation},
                               depth:       u64,
                               substitute:  maybe NamedValueDecoder) fail
{
    for ref item, index in items
    {
        try restoreNamedValue(destination + index * elementType.sizeof, elementType, item, allocations, depth + 1, substitute)
    }
}

// Replaces the content of a dynamic array with `count` default elements, or empty interfaces.
private func resizeNamedArray(data: [*] u8, elementType: typeinfo, count: u64) fail
{
    let initialize = Reflection.canDefaultInit(elementType)
    if not initialize and not Reflection.isInterface(elementType)
    {
        fail SerializationError{"TagBin named array elements must be default-initializable"}
    }

    Reflection.clearDynamicArray(data, elementType)
    for _ in count
    {
        discard Reflection.appendDynamicArrayElement(data, elementType, initialize)
    }
}

internal func findNamedValue(value: *const Value, name: string)->maybe *const Value fail
    where result from value
{
    for ref entry in try value.mapEntries() where try entry.key.textBytes() == cast([..] const u8, name)
    {
        return ref entry.value
    }

    return null
}
