#global namespace Serialization

using Swag, Core.Errors

// One serializable struct field with its precomputed wire metadata.
//
// Stores the wire key, the wire identity of the type, and the compression policy so
// serializers do not recompute them per instance.
public struct PlanField
{
    public
    {
        value:      Swag.TypeValue     // The reflected field this entry describes.
        key:        String             // Stable, human-readable wire key of the field.
        wireCrc:    u32                // Static wire identity of the field type.
        compressed: bool               // Whether the field payload is deflate compressed.
    }
}

// A contiguous group of numeric fields in a native record.
internal struct NumericFieldRun
{
    offset: u64
    size:   u64
}

// Precomputed serialization plan of one struct type.
//
// A plan is built once per type and shared by every encoder and decoder afterwards. It
// carries the filtered field list (fields marked [[Core.Serialization.NoSerialize]] are
// absent), the struct version, and the properties that select the wire layout of the
// struct. The field list, in order, is also the wire shape of the struct: the TagBin
// format stores it once per stream and references it from every instance.
public struct Plan
{
    public
    {
        structType: maybe *const Swag.TypeInfoStruct     // The type this plan describes.
        version:    u32                             // Value of the [[Core.Serialization.Version]] attribute, 0 when absent.
        hasVersion: bool                            // Whether the type carries a [[Core.Serialization.Version]] attribute.
        podFinal:   bool                            // Whether a final struct uses an unversioned field section.
        hasCustom:  bool                            // Whether the type implements [[Core.Serialization.ISerialize]] and drives its own fields.
        fields:     Array!{PlanField}               // The serializable fields, in declaration order.
        keyToIndex: HashTable!{string, u64}         // Maps a field key to its index in 'fields'.
    }

    internal
    {
        numericSize:    u64     // Packed size on the wire.
        numericStride:  u64     // Native record size, including padding.
        numericOffsets: Array!{u32}
        numericRuns:    Array!{NumericFieldRun}     // Empty when a single copy covers the native record.
    }
}

public impl Plan
{
    private mtd build(structType: *const Swag.TypeInfoStruct) fail
    {
        .structType = structType

        let version = Reflection.attributeValue(structType, Serialization.Version, "v")
        if version != null
        {
            .version    = assume cast (u32, version)
            .hasVersion = true
        }

        .podFinal  = Reflection.isPod(structType) and Reflection.hasAttribute(structType, Serialization.Final)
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

                .wireCrc    = wireTypeCrc(field.pointedType)
                .compressed = Reflection.hasAttribute(field, Compress) or
                              Reflection.hasAttribute(field.pointedType, Compress)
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

        .setNumericLayout(structType)
    }

    // Numeric bodies are valid when every field has a native encoding and separate storage.
    private mtd setNumericLayout(structType: *const Swag.TypeInfoStruct)
    {
        if .podFinal or
           .hasCustom or
           not Reflection.isPod(structType) or
           .fields.isEmpty() or
           .fields.count != structType.fields.count
        {
            return
        }

        let stride    = cast(u64, structType.sizeof)
        var memoryEnd = 0_u64
        var wireSize  = 0_u64
        for ref field in .fields
        {
            let type   = Reflection.resolveAliases(unwrap field.value.pointedType)
            let offset = cast(u64, field.value.offset)
            if field.compressed or
               offset < memoryEnd or
               offset > stride or
               type.sizeof > stride - offset or
               not Reflection.isNative(type) or
               Reflection.isRune(type) or
               Reflection.isBool(type) or
               not (Reflection.isInteger(type) or Reflection.isFloat(type))
            {
                return
            }

            memoryEnd = offset + type.sizeof
            wireSize  += type.sizeof
        }

        if wireSize > Swag.U32.Max
        {
            return
        }

        .numericOffsets.reserve(.fields.count)
        var wireOffset = 0_u64
        for ref field in .fields
        {
            let offset = cast(u64, field.value.offset)
            let width  = cast(u64, field.value.pointedType!.sizeof)
            .numericOffsets.add(cast(u32, wireOffset))
            wireOffset += width

            if wireSize != stride
            {
                let previous = .numericRuns.isEmpty() ? null : .numericRuns.backPtr()
                if previous and previous.offset + previous.size == offset
                {
                    previous.size += width
                }
                else
                {
                    .numericRuns.add({offset: offset, size: width})
                }
            }
        }

        .numericSize   = wireSize
        .numericStride = stride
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
