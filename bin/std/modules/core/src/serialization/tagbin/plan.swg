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

public impl TagBinPlan
{
    private mtd build(type: *const Swag.TypeInfoStruct) fail
    {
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
            if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields) or
               Reflection.hasAttribute(field, Serialization.NoSerialize) or
               Reflection.hasAttribute(fieldType, Serialization.NoSerialize)
            {
                if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
                {
                    .hasUnknownFields    = true
                    .unknownFieldsOffset = field.offset
                }

                continue
            }

            let idValue = Reflection.attributeValue(field, Serialization.TagBinFieldId, "value")
            Swag.assert(idValue != null)
            var planned: TagBinPlanField
            planned.value      = field.toValue()
            planned.id         = assume cast(u32, idValue)
            planned.compressed = Reflection.hasAttribute(field, Serialization.Compress) or
                                 Reflection.hasAttribute(fieldType, Serialization.Compress)
            if not planned.compressed and
               fieldType and
               fieldType.flags & .Nullable == 0
            {
                let resolvedFieldType = Reflection.resolveAliases(fieldType)
                if resolvedFieldType == #typeof(bool)
                {
                    planned.writeKind = .Boolean
                }
                else if resolvedFieldType == #typeof(s64)
                {
                    planned.writeKind = .Signed64
                }
                else if resolvedFieldType == #typeof(Core.String)
                {
                    planned.writeKind = .Text
                }
                else if Reflection.dynamicArrayElementType(resolvedFieldType) == #typeof(u8)
                {
                    planned.writeKind = .Bytes
                }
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
    var g_TagBinPlans:    HashTable!{u64, *TagBinPlan}
    var g_TagBinPlanPool: ArrayPtr!{TagBinPlan}
    var g_TagBinPlanLock: Swag.RWLock
}

// Looks up an already built plan without constructing or validating one. The direct
// encoder uses this before ISerialize so a cache miss retains callback-before-validation
// ordering for custom serializers.
#[Swag.NoDoc]
public func tagBinPlanIfCached(type: *const Swag.TypeInfoStruct)->maybe *const TagBinPlan
{
    let key = cast(u64, type)
    scope
    {
        Sync.sharedLock(ref g_TagBinPlanLock)
        let existing = g_TagBinPlans.tryFind(key)
        if existing
        {
            return existing.value
        }
    }

    return null
}

// Returns the cached validated TagBin field plan for a reflected record.
//
// Plans are shared across callers and remain valid for the process lifetime. Invalid stable
// type or field IDs fail with [[Core.Errors.SerializationError]].
#[Swag.NoDoc]
public func tagBinPlanFor(type: *const Swag.TypeInfoStruct)->*const TagBinPlan fail
{
    let key = cast(u64, type)
    scope
    {
        Sync.sharedLock(ref g_TagBinPlanLock)
        let existing = g_TagBinPlans.tryFind(key)
        if existing
        {
            return existing.value
        }
    }

    Sync.scopedLock(ref g_TagBinPlanLock)
    let existing = g_TagBinPlans.tryFind(key)
    if existing
    {
        return existing.value
    }

    var built: TagBinPlan
    try built.build(type)
    let plan = g_TagBinPlanPool.addNew()
    deref plan = #move built
    g_TagBinPlans.add(key, plan)
    return plan
}
