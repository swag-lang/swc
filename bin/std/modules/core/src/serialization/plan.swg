#global namespace Serialization

using Swag, Core.Errors

// One serializable struct field with its precomputed wire metadata.
//
// Keeps the stable field key beside the reflected field.
public struct PlanField
{
    public
    {
        value:      Swag.TypeValue     // The reflected field this entry describes.
        key:        String             // Stable, human-readable wire key of the field.
    }
}

// Precomputed serialization plan of one struct type.
//
// A plan is built once per type and shared by every encoder and decoder afterwards. It
// carries the filtered field list (fields marked [[Core.Serialization.NoSerialize]] are
// absent) and the mapping from field keys to reflected fields.
public struct Plan
{
    public
    {
        structType: maybe *const Swag.TypeInfoStruct     // The type this plan describes.
        hasCustom:  bool                            // Whether the type implements [[Core.Serialization.ISerialize]] and drives its own fields.
        fields:     Array!{PlanField}               // The serializable fields, in declaration order.
        keyToIndex: HashTable!{string, u64}         // Maps a field key to its index in 'fields'.
    }

}

public impl Plan
{
    private mtd build(structType: *const Swag.TypeInfoStruct) fail
    {
        .structType = structType

        .hasCustom = Reflection.hasInterface(structType, ISerialize)

        // Reserve before borrowing keys from the fields, including inline string storage.
        .fields.reserve(structType.fields.count)
        for field in structType.fields
        {
            if Reflection.hasAttribute(field, NoSerialize) or Reflection.hasAttribute(field.pointedType, NoSerialize)
            {
                continue
            }

            Swag.assert(field.pointedType != null)

            with var planned: PlanField
            {
                .value = field
                .key   = wireFieldKey(field)
                if .key == ""
                {
                    fail SerializationError{"serialized field needs a non-empty key", field: field}
                }

            }

            let existing = .keyToIndex.tryFind(planned.key.toString())
            if existing
            {
                let message = Format.toString("serialized struct [[%]] fields [[%]] and [[%]] use key [[%]]",
                                              structType.fullname,
                                              .fields[existing.value].value.name,
                                              field.name,
                                              planned.key)
                fail SerializationError{Errors.mkString(message), field: field}
            }

            let index = .fields.count
            .fields.add(#move planned)
            .keyToIndex.add(.fields.backPtr().key.toString(), index)
        }
    }

    // Returns the plan field whose wire key is `key`, or null when there is none.
    mtd const fieldByKey(key: string)->maybe *const PlanField
    {
        let entry = .keyToIndex.tryFind(key)
        if not entry
        {
            return null
        }

        return .fields.storage() + entry.value
    }
}

// Plans are built once per reflected type and shared behind a lock. Pointer identity keeps
// two unrelated types from sharing a plan when their runtime CRCs collide.

private
{
    var g_Plans:    HashTable!{u64, *Plan}
    var g_PlanPool: ArrayPtr!{Plan}
    var g_PlanLock: Swag.RWLock
}

// Returns the shared serialization plan of a struct type, building it on first use.
public func planFor(structType: *const Swag.TypeInfoStruct)->*const Plan fail
{
    let key = cast(u64, structType)

    // Fast path: the plan already exists.
    scope
    {
        Sync.sharedLock(ref g_PlanLock)
        let existing = g_Plans.tryFind(key)
        if existing
        {
            return existing.value
        }
    }

    Sync.scopedLock(ref g_PlanLock)

    // Another thread can have built the plan between the two locks.
    let existing = g_Plans.tryFind(key)
    if existing
    {
        return existing.value
    }

    var built: Plan
    try built.build(structType)
    let plan = g_PlanPool.addNew()
    deref plan = #move built
    g_Plans.add(key, plan)
    return plan
}
