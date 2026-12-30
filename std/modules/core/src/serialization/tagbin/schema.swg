#global public
#global namespace Serialization
#global #[Swag.StrictSafety]

using Swag, Core.Errors

// Stores one unknown TagBin record field for forward-compatible edits.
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

// Resolves the nonzero stable UUID required for a TagBin record.
//
// The type must have a valid [[Core.Serialization.TagBinTypeId]] attribute or the call fails
// with [[Core.Errors.SerializationError]].
public func tagBinTypeId(type: *const Swag.TypeInfoStruct)->Guid128 fail
{
    let value = Reflection.attributeValue(type, Serialization.TagBinTypeId, "value")
    if value == null
    {
        fail SerializationError{"TagBin struct is missing Serialization.TagBinTypeId"}
    }

    let text = assume cast (string, value)
    var result: Guid128
    if not Guid128.tryParse(text, ref result) or result.isNull()
    {
        fail SerializationError{"TagBin type ID must be a nonzero UUID"}
    }

    return result
}

// Returns whether a record field travels on the wire under its own ID.
internal func isTagBinField(field: *const Swag.TypeField)->bool
{
    return not Reflection.hasAttribute(field, TagBinUnknownFields) and not isExcludedField(field)
}

// Checks the explicit stable field IDs of one reflected struct.
//
// Fields excluded with Serialization.NoSerialize do not participate in the wire schema.
// Missing, zero, or duplicate IDs fail with [[Core.Errors.SerializationError]].
public func validateTagBinFieldIds(type: *const Swag.TypeInfoStruct) fail
{
    // A tagged case is selected by its tag rather than by a record field ID.
    if TagBin.isTagBinTaggedUnion(type)
    {
        return
    }

    var ids: Array!{u32}
    var unknownFieldSidecars = 0_u64
    for field in type.fields
    {
        if Reflection.hasAttribute(field, Serialization.TagBinUnknownFields)
        {
            unknownFieldSidecars += 1
            let elementType = Reflection.dynamicArrayElementType(field.pointedType())
            if elementType != #typeof(Serialization.UnknownField)
            {
                fail SerializationError{"TagBin unknown-field sidecar must be Array!{Serialization.UnknownField}", field: field.toValue()}
            }

            continue
        }

        if isExcludedField(field)
        {
            continue
        }

        let value = Reflection.attributeValue(field, Serialization.TagBinFieldId, "value")
        if value == null
        {
            fail SerializationError{"TagBin serialized field is missing Serialization.TagBinFieldId", field: field.toValue()}
        }

        let id = assume cast (u32, value)
        if not id
        {
            fail SerializationError{"TagBin field ID cannot be zero", field: field.toValue()}
        }

        if ids.contains(id)
        {
            fail SerializationError{"TagBin field IDs must be unique within a struct", field: field.toValue()}
        }

        ids.add(id)
    }

    if unknownFieldSidecars > 1
    {
        fail SerializationError{"TagBin struct can declare only one unknown-field sidecar"}
    }
}

// Resolves a record's stable type ID and validates its direct serialized fields.
//
// Nested record schemas should also be validated with this helper. The returned ID is the
// nonzero [[Core.Guid128]] written in the record envelope; invalid metadata fails with
// [[Core.Errors.SerializationError]].
public func validateTagBinSchema(type: *const Swag.TypeInfoStruct)->Guid128 fail
{
    let typeId = try tagBinTypeId(type)
    try validateTagBinFieldIds(type)
    return typeId
}

// Validates a group of record schemas and rejects duplicate type IDs.
//
// Each type must pass [[Core.Serialization.validateTagBinSchema]] and have a unique stable
// [[Core.Serialization.TagBinTypeId]]. Invalid or duplicate schemas fail with
// [[Core.Errors.SerializationError]].
public func validateTagBinTypeSet(types: [..] const (*const Swag.TypeInfoStruct)) fail
{
    var ids: Array!{Guid128}
    for type in types
    {
        let id = try validateTagBinSchema(type)
        if ids.contains(id)
        {
            fail SerializationError{"TagBin type IDs must be unique"}
        }

        ids.add(id)
    }
}
