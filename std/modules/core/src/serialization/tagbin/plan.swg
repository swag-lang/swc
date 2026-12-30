#global public
#global namespace Serialization

using Swag, Core.Errors

#[Swag.NoDoc]
public enum TagBinPlanWriteKind: u8
{
    Unsupported
    Boolean
    Signed64
    Text
    Bytes
}

// Describes one serialized field in a cached TagBin schema plan.
#[Swag.NoDoc]
public struct TagBinPlanField
{
    public
    {
        value:      Swag.TypeValue          // Reflected field metadata used by the direct backend.
        id:         u32                     // Stable nonzero field identifier written on the wire.
        compressed: bool                    // Whether compression is requested by an attribute.
        writeKind:  TagBinPlanWriteKind     // A direct scalar/blob encoding supported by the typed writer.
    }
}

// Caches the validated identity and stable field order of a reflected TagBin record.
#[Swag.NoDoc]
public struct TagBinPlan
{
    public
    {
        structType:          maybe *const Swag.TypeInfoStruct     // Reflected record schema that produced this plan.
        typeId:              Guid128                     // Stable nonzero UUID for the record.
        version:             u32                         // Schema version written in the document header.
        fields:              Array!{TagBinPlanField}     // Serialized fields in ascending ID order.
        idToIndex:           HashTable!{u32, u64}        // Lookup from stable field ID to `fields` index.
        hasUnknownFields:    bool                        // Whether the schema has an unknown-field sidecar.
        unknownFieldsOffset: u64                         // Byte offset of that sidecar in the struct.
        hasISerialize:       bool                        // Whether this record supplies custom serialization.
    }
}

// Returns the direct encoding of a field type, or `Unsupported` when only the general writer handles it.
private func plannedWriteKind(type: typeinfo)->TagBinPlanWriteKind
{
    if type == #typeof(bool)
    {
        return .Boolean
    }

    if type == #typeof(s64)
    {
        return .Signed64
    }

    if type == #typeof(Core.String)
    {
        return .Text
    }

    return Reflection.dynamicArrayElementType(type) == #typeof(u8) ? .Bytes : .Unsupported
}

public impl TagBinPlan
{
    private mtd build(type: *const Swag.TypeInfoStruct) fail
    {
        if TagBin.isTagBinTaggedUnion(type)
        {
            fail UnsupportedFormatError{"TagBin tagged unions require reflected typed or named serialization"}
        }

        .structType    = type
        .typeId        = try Serialization.validateTagBinSchema(type)
        .hasISerialize = Reflection.hasInterface(type, Serialization.ISerialize)
        let version = Reflection.attributeValue(type, Serialization.Version, "v")
        if version != null
        {
            .version = assume cast(u32, version)
        }

        for field in type.fields
        {
            let fieldType = field.pointedType()
            if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
            {
                .hasUnknownFields    = true
                .unknownFieldsOffset = field.offset
                continue
            }

            if isExcludedField(field)
            {
                continue
            }

            let idValue = Reflection.attributeValue(field, Serialization.TagBinFieldId, "value")
            Swag.assert(idValue != null)
            var planned: TagBinPlanField
            planned.value      = field.toValue()
            planned.id         = assume cast(u32, idValue)
            planned.compressed = Reflection.hasAttribute(field, Serialization.Compress) or
                                 Reflection.hasAttribute(fieldType, Serialization.Compress)
            if not planned.compressed and fieldType and not (fieldType.flags & .Nullable)
            {
                planned.writeKind = plannedWriteKind(Reflection.resolveAliases(fieldType))
            }

            .fields.add(planned)
        }

        .fields.sort(func(left, right: TagBinPlanField)->s32 => left.id <=> right.id)
        .idToIndex.reserve(.fields.count * 2)
        for planned, index in .fields
        {
            if .idToIndex.contains(planned.id)
            {
                fail SerializationError{"TagBin field IDs must be unique within a struct"}
            }

            .idToIndex.add(planned.id, index)
        }
    }

    #[Swag.NoDoc]
    mtd const fieldById(id: u32)->maybe *const TagBinPlanField
    {
        let found = .idToIndex.tryFind(id)
        if not found
        {
            return null
        }

        return .fields.storage() + found.value
    }
}

private
{
    #[Swag.Level("Plan")]
    var g_TagBinPlanLock: Swag.RWLock

    #[Swag.GuardedBy("g_TagBinPlanLock")]
    var g_TagBinPlans: HashTable!{u64, *TagBinPlan}

    #[Swag.GuardedBy("g_TagBinPlanLock")]
    var g_TagBinPlanPool: ArrayPtr!{TagBinPlan}
}

// Looks up an already built plan without constructing or validating one. The direct
// encoder uses this before ISerialize so a cache miss retains callback-before-validation
// ordering for custom serializers.
#[Swag.NoDoc]
public func tagBinPlanIfCached(type: *const Swag.TypeInfoStruct)->maybe *const TagBinPlan
{
    Sync.sharedLock(ref g_TagBinPlanLock)
    let existing = g_TagBinPlans.tryFind(cast(u64, type))
    return existing ? existing.value : null
}

// Returns the cached validated TagBin field plan for a reflected record.
//
// Plans are shared across callers and remain valid for the process lifetime. Invalid stable
// type or field IDs fail with [[Core.Errors.SerializationError]].
#[Swag.NoDoc]
public func tagBinPlanFor(type: *const Swag.TypeInfoStruct)->*const TagBinPlan fail
{
    if let cached = tagBinPlanIfCached(type)
    {
        return cached
    }

    Sync.scopedLock(ref g_TagBinPlanLock)

    // Another thread can have built the plan between the two locks.
    let key      = cast(u64, type)
    let existing = g_TagBinPlans.tryFind(key)
    if existing
    {
        return existing.value
    }

    Memory.useProcessAllocator()
    var built: TagBinPlan
    try built.build(type)
    let plan = g_TagBinPlanPool.addNew()
    deref plan = #move built
    g_TagBinPlans.add(key, plan)
    return plan
}
