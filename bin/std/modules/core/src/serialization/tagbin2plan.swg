#global public
#global namespace Serialization

using Swag, Core.Errors

#[Swag.NoDoc]
public enum TagBin2PlanWriteKind: u8
{
    Unsupported
    Boolean
    Signed64
    Text
    Bytes
}

// Describes one serialized field in a cached TagBin v2 schema plan.
#[Swag.NoDoc]
public struct TagBin2PlanField
{
    public
    {
        value:      Swag.TypeValue           // Reflected field metadata used by the direct backend.
        id:         u32                      // Stable nonzero field identifier written on the wire.
        compressed: bool                     // Whether compression is requested by an attribute.
        writeKind:  TagBin2PlanWriteKind     // A direct scalar/blob encoding supported by the typed writer.
    }
}

// Caches the validated identity and stable field order of a reflected TagBin v2 record.
#[Swag.NoDoc]
public struct TagBin2Plan
{
    public
    {
        structType:          maybe *const Swag.TypeInfoStruct     // Reflected record schema that produced this plan.
        typeId:              Guid128                         // Stable nonzero UUID for the record.
        version:             u32                             // Schema version written in the document header.
        fields:              Array!{TagBin2PlanField}        // Serialized fields in ascending ID order.
        idToIndex:           HashTable!{u32, u64}            // Lookup from stable field ID to `fields` index.
        hasUnknownFields:    bool                            // Whether the schema has an unknown-field sidecar.
        unknownFieldsOffset: u64                             // Byte offset of that sidecar in the struct.
        hasISerialize:       bool                            // Whether this record supplies custom serialization.
    }
}

public impl TagBin2Plan
{
    private mtd build(type: *const Swag.TypeInfoStruct) fail
    {
        .structType    = type
        .typeId        = try Serialization.validateTagBin2Schema(type)
        .hasISerialize = Reflection.hasInterface(type, Serialization.ISerialize)
        let version = Reflection.attributeValue(type, Serialization.Version, "v")
        if version != null
        {
            .version = assume cast(u32, version)
        }

        for field in type.fields
        {
            if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields) or
               Reflection.hasAttribute(field, Serialization.NoSerialize) or
               Reflection.hasAttribute(field.pointedType, Serialization.NoSerialize)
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
            var planned: TagBin2PlanField
            planned.value      = field
            planned.id         = assume cast(u32, idValue)
            planned.compressed = Reflection.hasAttribute(field, Serialization.Compress) or
                                 Reflection.hasAttribute(field.pointedType, Serialization.Compress)
            if not planned.compressed and
               field.pointedType and
               field.pointedType.flags & .Nullable == 0
            {
                let fieldType = Reflection.resolveAliases(field.pointedType)
                if fieldType == #typeof(bool)
                {
                    planned.writeKind = .Boolean
                }
                else if fieldType == #typeof(s64)
                {
                    planned.writeKind = .Signed64
                }
                else if fieldType == #typeof(Core.String)
                {
                    planned.writeKind = .Text
                }
                else if Reflection.dynamicArrayElementType(fieldType) == #typeof(u8)
                {
                    planned.writeKind = .Bytes
                }
            }

            .fields.add(planned)
        }

        .fields.sort(func(left, right: TagBin2PlanField)->s32 => left.id <=> right.id)
        .idToIndex.reserve(.fields.count * 2)
        for planned, index in .fields
        {
            if .idToIndex.contains(planned.id)
            {
                fail SerializationError{"TagBin v2 field IDs must be unique within a struct"}
            }

            .idToIndex.add(planned.id, index)
        }
    }

    #[Swag.NoDoc]
    mtd const fieldById(id: u32)->maybe *const TagBin2PlanField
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
    var g_TagBin2Plans:    HashTable!{u64, *TagBin2Plan}
    var g_TagBin2PlanPool: ArrayPtr!{TagBin2Plan}
    var g_TagBin2PlanLock: Swag.RWLock
}

// Looks up an already built plan without constructing or validating one. The direct
// encoder uses this before ISerialize so a cache miss retains callback-before-validation
// ordering for custom serializers.
#[Swag.NoDoc]
public func tagBin2PlanIfCached(type: *const Swag.TypeInfoStruct)->maybe *const TagBin2Plan
{
    let key = cast(u64, type)
    scope
    {
        Sync.sharedLock(ref g_TagBin2PlanLock)
        let existing = g_TagBin2Plans.tryFind(key)
        if existing
        {
            return existing.value
        }
    }

    return null
}

// Returns the cached validated TagBin v2 field plan for a reflected record.
//
// Plans are shared across callers and remain valid for the process lifetime. Invalid stable
// type or field IDs fail with [[Core.Errors.SerializationError]].
#[Swag.NoDoc]
public func tagBin2PlanFor(type: *const Swag.TypeInfoStruct)->*const TagBin2Plan fail
{
    let key = cast(u64, type)
    scope
    {
        Sync.sharedLock(ref g_TagBin2PlanLock)
        let existing = g_TagBin2Plans.tryFind(key)
        if existing
        {
            return existing.value
        }
    }

    Sync.scopedLock(ref g_TagBin2PlanLock)
    let existing = g_TagBin2Plans.tryFind(key)
    if existing
    {
        return existing.value
    }

    var built: TagBin2Plan
    try built.build(type)
    let plan = g_TagBin2PlanPool.addNew()
    deref plan = #move built
    g_TagBin2Plans.add(key, plan)
    return plan
}
