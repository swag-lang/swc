#global public
#global namespace Serialization

using Swag, Core.Errors

// Stores one unknown TagBin v2 record field for forward-compatible edits.
//
// Use this type in an `Array!{Serialization.UnknownField}` field marked with
// [[Core.Serialization.TagBinUnknownFields]]. Typed decoders also use owned entries to keep
// backing storage alive for borrowed `string` fields.
public struct UnknownField
{
    public
    {
        id:             u32        // Stable field identifier from the wire.
        value:          Value      // Decoded generic value retained for re-encoding.
        ownsStringView: bool       // True when this entry owns backing storage for a borrowed string field.
        stringOwner:    String     // Owned UTF-8 storage backing a borrowed string field view.
    }
}

// Resolves the nonzero stable UUID required for a TagBin v2 record.
//
// The type must have a valid [[Core.Serialization.TagBinTypeId]] attribute or the call fails
// with [[Core.Errors.SerializationError]].
public func tagBin2TypeId(type: *const Swag.TypeInfoStruct)->Guid128 fail
{
    let value = Reflection.attributeValue(type, Serialization.TagBinTypeId, "value")
    if value == null
    {
        fail SerializationError{"TagBin v2 struct is missing Serialization.TagBinTypeId"}
    }

    let text = assume cast (string, value)
    var result: Guid128
    if not Guid128.tryParse(text, ref result) or result.isNull()
    {
        fail SerializationError{"TagBin v2 type ID must be a nonzero UUID"}
    }

    return result
}

// Checks the explicit stable field IDs of one reflected struct.
//
// Fields excluded with Serialization.NoSerialize do not participate in the wire schema.
// Missing, zero, or duplicate IDs fail with [[Core.Errors.SerializationError]].
public func validateTagBin2FieldIds(type: *const Swag.TypeInfoStruct) fail
{
    var ids: Array!{u32}
    var unknownFieldSidecars = 0_u64
    for field in type.fields
    {
        if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
        {
            unknownFieldSidecars += 1
            let elementType = Reflection.dynamicArrayElementType(field.pointedType)
            if elementType != #typeof(Serialization.UnknownField)
            {
                fail SerializationError{"TagBin v2 unknown-field sidecar must be Array!{Serialization.UnknownField}", field: field}
            }

            continue
        }

        if Reflection.hasAttribute(field, Serialization.NoSerialize) or
           Reflection.hasAttribute(field.pointedType, Serialization.NoSerialize)
        {
            continue
        }

        let value = Reflection.attributeValue(field, Serialization.TagBinFieldId, "value")
        if value == null
        {
            fail SerializationError{"TagBin v2 serialized field is missing Serialization.TagBinFieldId", field: field}
        }

        let id = assume cast (u32, value)
        if not id
        {
            fail SerializationError{"TagBin v2 field ID cannot be zero", field: field}
        }

        for existing in ids
        {
            if existing == id
            {
                fail SerializationError{"TagBin v2 field IDs must be unique within a struct", field: field}
            }
        }

        ids.add(id)
    }

    if unknownFieldSidecars > 1
    {
        fail SerializationError{"TagBin v2 struct can declare only one unknown-field sidecar"}
    }
}

// Resolves a record's stable type ID and validates its direct serialized fields.
//
// Nested record schemas should also be validated with this helper. The returned ID is the
// nonzero [[Core.Guid128]] written in the record envelope; invalid metadata fails with
// [[Core.Errors.SerializationError]].
public func validateTagBin2Schema(type: *const Swag.TypeInfoStruct)->Guid128 fail
{
    let typeId = try tagBin2TypeId(type)
    try validateTagBin2FieldIds(type)
    return typeId
}

// Validates a group of record schemas and rejects duplicate type IDs.
//
// Each type must pass [[Core.Serialization.validateTagBin2Schema]] and have a unique stable
// [[Core.Serialization.TagBinTypeId]]. Invalid or duplicate schemas fail with
// [[Core.Errors.SerializationError]].
public func validateTagBin2TypeSet(types: [..] const (*const Swag.TypeInfoStruct)) fail
{
    var ids: Array!{Guid128}
    for type in types
    {
        let id = try validateTagBin2Schema(type)
        for existing in ids
        {
            if existing == id
            {
                fail SerializationError{"TagBin v2 type IDs must be unique"}
            }
        }

        ids.add(id)
    }
}
