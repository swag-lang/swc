#global #[Swag.StrictSafety]
#global public
#global namespace Serialization

using Core.Errors

// Identifies the value stored by a generic serialization value.
enum ValueKind
{
    Null          // No value payload.
    Boolean       // A true or false value.
    Signed        // A signed 64-bit integer.
    Unsigned      // An unsigned 64-bit integer.
    Float32       // An IEEE-754 binary32 value.
    Float64       // An IEEE-754 binary64 value.
    Text          // A UTF-8 string.
    Bytes         // An opaque byte string.
    Array         // An ordered sequence of values.
    Map           // An ordered collection of key and value pairs.
    Record        // A typed collection of stable numeric fields.
    Extension     // An opaque value identified by a registered type ID.
    Opaque        // A value kind this reader does not interpret.
}

// What is known of the kinds of the items of an array.
internal enum ItemKindState: u8
{
    Empty     // No item yet.
    Same      // Every item has the recorded kind.
    Mixed     // Items of several kinds.
}

internal struct ValueMapEntry
{
    key:   Value
    value: Value
}

internal struct ValueField
{
    id:    u32
    value: Value
}

internal struct ValueRecordPayload
{
    typeId:        Guid128
    schemaVersion: u32
    fields:        Array!{ValueField}
}

internal struct ValueExtensionPayload
{
    typeId:        Guid128
    schemaVersion: u32
    bytes:         Array!{u8}
}

internal struct ValueOpaquePayload
{
    kind:  u8
    bytes: Array!{u8}
}

internal union ValuePayload(ValueKind)
{
    case .Boolean:
    booleanValue: bool
    case .Signed:
    signedValue: s64
    case .Unsigned:
    unsignedValue: u64
    case .Float32:
    float32Bits: u32
    case .Float64:
    float64Bits: u64
    case .Text:
    textValue: String
    case .Bytes:
    bytesValue: Array!{u8}
    case .Array:
    items: Array!{Value}
    case .Map:
    entries: Array!{ValueMapEntry}
    case .Record:
    record: ValueRecordPayload
    case .Extension:
    extension: ValueExtensionPayload
    case .Opaque:
    opaque: ValueOpaquePayload
}

// Returns the index of field `id`, or `U64.Max` when it is absent.
private func fieldIndex(fields: [..] const ValueField, id: u32)->u64
{
    for ref field, index in fields where field.id == id
    {
        return index
    }

    return Swag.U64.Max
}

// Owns one typed value that can be nested in arrays, maps, records, or extensions.
//
// Factories establish the value kind and its payload. Collection methods copy their values,
// and accessors return owned copies; callers can update a nested value with `setItem`,
// `setEntry`, or `setField` without retaining a pointer into this value. This keeps edits
// explicit so a wire reader can discard encoding metadata for a changed value.
#[Swag.Opaque]
struct Value
{
    internal
    {
        payload:             ValuePayload = .Null
        legacyArrayEncoding: bool
        arrayItemKind:       ValueKind
        arrayKindState:      ItemKindState
    }
}

public impl Value
{
    private mtd recordArrayItemKind(kind: ValueKind)
    {
        if .arrayKindState == .Empty
        {
            .arrayItemKind  = kind
            .arrayKindState = .Same
        }
        else if .arrayItemKind != kind
        {
            .arrayKindState = .Mixed
        }
    }

    // Finds again whether the items have one kind. `removed` is the index of an item that is about to leave the array.
    private mtd recomputeArrayKindState(removed = Swag.U64.Max)
    {
        .arrayKindState = .Empty
        if not (.payload is .Array)
        {
            return
        }

        for ref item, index in .payload.items where index != removed
        {
            .recordArrayItemKind(item.valueKind())
        }
    }

    // Creates the null value.
    func nullValue()->Value
    {
        return {payload: .Null}
    }

    // Creates a boolean value.
    func fromBool(value: bool)->Value
    {
        return {payload: .Boolean{value}}
    }

    // Creates a signed 64-bit integer value.
    func fromS64(value: s64)->Value
    {
        return {payload: .Signed{value}}
    }

    // Creates an unsigned 64-bit integer value.
    func fromU64(value: u64)->Value
    {
        return {payload: .Unsigned{value}}
    }

    // Creates an IEEE-754 binary32 value.
    func fromF32(value: f32)->Value
    {
        return {payload: .Float32{cast #bit (u32, value)}}
    }

    // Creates an IEEE-754 binary64 value.
    func fromF64(value: f64)->Value
    {
        return {payload: .Float64{cast #bit (u64, value)}}
    }

    // Creates a UTF-8 text value by copying the borrowed string.
    //
    // Fails when `value` is not valid UTF-8.
    func fromText(value: string)->Value fail
    {
        if not Utf8.isValid(cast([..] const u8, value))
        {
            fail SerializationError{"serialization text is not valid UTF-8"}
        }

        return fromValidatedText(value)
    }

    // Copies UTF-8 text that a caller has already validated.
    internal func fromValidatedText(value: string)->Value
    {
        return {payload: .Text{String.from(value)}}
    }

    // Creates a byte string by copying the borrowed bytes.
    func fromBytes(value: [..] const u8)->Value
    {
        var result: #returntype
        var bytes:  Array!{u8}
        bytes.add(value)
        result.payload = .Bytes
        result.payload.bytesValue = #move bytes
        return result
    }

    // Creates an empty array value.
    func array()->Value
    {
        return {payload: .Array{}}
    }

    // Creates an empty map. Keys and values may be any serializable [[Core.Serialization.Value]] kind.
    func map()->Value
    {
        return {payload: .Map{}}
    }

    // Creates a typed record with a stable type ID and schema version.
    //
    // Fails when `typeId` is the all-zero ID.
    func record(typeId: Guid128, schemaVersion: u32)->Value fail
    {
        if typeId.isNull()
        {
            fail SerializationError{"serialization record type ID cannot be null"}
        }

        return {payload: .Record{typeId: typeId, schemaVersion: schemaVersion}}
    }

    // Creates an opaque extension value with owned payload bytes.
    //
    // Fails when `typeId` is the all-zero ID.
    func extension(typeId: Guid128, schemaVersion: u32, payload: [..] const u8)->Value fail
    {
        if typeId.isNull()
        {
            fail SerializationError{"serialization extension type ID cannot be null"}
        }

        var bytes: Array!{u8}
        bytes.add(payload)
        return {payload: .Extension{typeId: typeId, schemaVersion: schemaVersion, bytes: #move bytes}}
    }

    // Creates an opaque future value kind with owned payload bytes.
    //
    // `kind` must be in the unassigned wire range 13 through 255. Values in the assigned
    // range use their corresponding factory instead.
    func opaque(kind: u8, payload: [..] const u8)->Value fail
    {
        if kind < 13
        {
            fail SerializationError{"opaque value kind is in the assigned wire range"}
        }

        var bytes: Array!{u8}
        bytes.add(payload)
        return {payload: .Opaque{kind: kind, bytes: #move bytes}}
    }

    // Returns the kind of this value.
    mtd const valueKind()->ValueKind => Swag.kindOf(.payload)

    // Returns this value as a boolean or fails when it has another kind.
    mtd const asBool()->bool fail
    {
        if not (.payload is .Boolean)
        {
            fail SerializationError{"serialization value is not a boolean"}
        }

        return .payload.booleanValue
    }

    // Returns this value as a signed 64-bit integer or fails when it has another kind.
    mtd const asS64()->s64 fail
    {
        if not (.payload is .Signed)
        {
            fail SerializationError{"serialization value is not a signed integer"}
        }

        return .payload.signedValue
    }

    // Returns this value as an unsigned 64-bit integer or fails when it has another kind.
    mtd const asU64()->u64 fail
    {
        if not (.payload is .Unsigned)
        {
            fail SerializationError{"serialization value is not an unsigned integer"}
        }

        return .payload.unsignedValue
    }

    // Returns this value as an IEEE-754 binary32 value or fails when it has another kind.
    mtd const asF32()->f32 fail
    {
        if not (.payload is .Float32)
        {
            fail SerializationError{"serialization value is not a binary32 number"}
        }

        return cast #bit (f32, .payload.float32Bits)
    }

    // Returns this value as an IEEE-754 binary64 value or fails when it has another kind.
    mtd const asF64()->f64 fail
    {
        if not (.payload is .Float64)
        {
            fail SerializationError{"serialization value is not a binary64 number"}
        }

        return cast #bit (f64, .payload.float64Bits)
    }

    internal mtd const scalarBooleanValue()->bool
    {
        Swag.assert(.payload is .Boolean)
        return .payload.booleanValue
    }

    internal mtd const scalarSignedValue()->s64
    {
        Swag.assert(.payload is .Signed)
        return .payload.signedValue
    }

    internal mtd const scalarUnsignedValue()->u64
    {
        Swag.assert(.payload is .Unsigned)
        return .payload.unsignedValue
    }

    internal mtd const scalarFloat32Bits()->u32
    {
        Swag.assert(.payload is .Float32)
        return .payload.float32Bits
    }

    internal mtd const scalarFloat64Bits()->u64
    {
        Swag.assert(.payload is .Float64)
        return .payload.float64Bits
    }

    // Returns an owned copy of this value's UTF-8 text or fails when it has another kind.
    mtd const asText()->String fail
    {
        if not (.payload is .Text)
        {
            fail SerializationError{"serialization value is not text"}
        }

        return .payload.textValue
    }

    internal mtd const textBytes()->[..] const u8 fail
        where result from me
    {
        if not (.payload is .Text)
        {
            fail SerializationError{"serialization value is not text"}
        }

        return cast([..] const u8, .payload.textValue)
    }

    // Returns an owned copy of this value's bytes or fails when it has another kind.
    mtd const asBytes()->Array!{u8} fail
    {
        if not (.payload is .Bytes)
        {
            fail SerializationError{"serialization value is not a byte string"}
        }

        return .payload.bytesValue
    }

    internal mtd const bytesView()->[..] const u8 fail
        where result from me
    {
        if not (.payload is .Bytes)
        {
            fail SerializationError{"serialization value is not a byte string"}
        }

        return .payload.bytesValue.toSlice()
    }

    internal mtd textBuffer()->*String
        where result from me
    {
        Swag.assert(.payload is .Text)
        return ref .payload.textValue
    }

    internal mtd bytesBuffer()->*Array!{u8}
        where result from me
    {
        Swag.assert(.payload is .Bytes)
        return ref .payload.bytesValue
    }

    internal mtd arrayBuffer()->*Array!{Value}
        where result from me
    {
        Swag.assert(.payload is .Array)
        return ref .payload.items
    }

    internal mtd recordFieldsBuffer()->*Array!{ValueField}
        where result from me
    {
        Swag.assert(.payload is .Record)
        return ref .payload.record.fields
    }

    // Returns the number of children in an array, map, or record.
    mtd const count()->u64
    {
        switch .payload
        {
        case .Array:  return .payload.items.count
        case .Map:    return .payload.entries.count
        case .Record: return .payload.record.fields.count
        default:      return 0
        }
    }

    internal mtd const arrayItems()->[..] const Value fail
        where result from me
    {
        if not (.payload is .Array)
        {
            fail SerializationError{"serialization value is not an array"}
        }

        return .payload.items.toSlice()
    }

    internal mtd const mapEntries()->[..] const ValueMapEntry fail
        where result from me
    {
        if not (.payload is .Map)
        {
            fail SerializationError{"serialization value is not a map"}
        }

        return .payload.entries.toSlice()
    }

    internal mtd const recordFields()->[..] const ValueField fail
        where result from me
    {
        if not (.payload is .Record)
        {
            fail SerializationError{"serialization value is not a record"}
        }

        return .payload.record.fields.toSlice()
    }

    // Reserves storage for decoder-owned collection children without changing the value.
    internal mtd reserveArrayItems(capacity: u64) fail
        where ends .payload
    {
        if not (.payload is .Array)
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .payload.items.reserve(capacity)
    }

    // Reserves a packed decoder array and records its known homogeneous item kind.
    internal mtd reservePackedArrayItems(capacity: u64, itemKind: ValueKind) fail
        where ends .payload
    {
        if not (.payload is .Array)
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .payload.items.reserve(capacity)
        .arrayItemKind       = itemKind
        .arrayKindState      = .Same
        .legacyArrayEncoding = false
    }

    internal mtd reserveMapEntries(capacity: u64) fail
        where ends .payload
    {
        if not (.payload is .Map)
        {
            fail SerializationError{"serialization value is not a map"}
        }

        .payload.entries.reserve(capacity)
    }

    internal mtd reserveRecordFields(capacity: u64) fail
        where ends .payload
    {
        if not (.payload is .Record)
        {
            fail SerializationError{"serialization value is not a record"}
        }

        .payload.record.fields.reserve(capacity)
    }

    // Returns an owned copy of an array item at `index`.
    mtd const item(index: u64)->Value fail
    {
        if not (.payload is .Array) or index >= .payload.items.count
        {
            fail SerializationError{"serialization array index is out of range"}
        }

        return .payload.items[index]
    }

    // Appends an owned copy of `value` to this array.
    mtd append(value: Value) fail
        where ends .payload
    {
        if not (.payload is .Array)
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .recordArrayItemKind(value.valueKind())
        .payload.items.add(value)
        .legacyArrayEncoding = false
    }

    // Appends packed scalar items in place without a temporary value. The packed decoder seeds
    // the array's item kind and reserves its storage before calling these methods.
    internal mtd appendBoolItem(value: bool)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceInitAddress()[0].payload = .Boolean{value}
        }
    }

    internal mtd appendSignedItem(value: s64)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceInitAddress()[0].payload = .Signed{value}
        }
    }

    internal mtd appendUnsignedItem(value: u64)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceInitAddress()[0].payload = .Unsigned{value}
        }
    }

    internal mtd appendFloat32BitsItem(bits: u32)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceInitAddress()[0].payload = .Float32{bits}
        }
    }

    internal mtd appendFloat64BitsItem(bits: u64)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceInitAddress()[0].payload = .Float64{bits}
        }
    }

    internal mtd appendValidatedTextItem(value: string)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceInitAddress()[0].payload = .Text{String.from(value)}
        }
    }

    internal mtd appendMove(value: #move Value) fail
        where ends .payload
    {
        if not (.payload is .Array)
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .recordArrayItemKind(value.valueKind())
        .payload.items.add(#move value)
        .legacyArrayEncoding = false
    }

    // Appends an item in the generic decoder after its array capacity is reserved.
    internal mtd appendDecodedArrayItem(value: #move Value)
        where ends .payload
    {
        Swag.assert(.payload is .Array)
        .recordArrayItemKind(value.valueKind())
        #[Swag.Trusted("the element that the call appends is at the address that it returns")]
        {
            .payload.items.emplaceAddress()[0] = #nodrop #move value
        }
    }

    // Replaces an array item with an owned copy of `value`.
    mtd setItem(index: u64, value: Value) fail
        where ends .payload
    {
        if not (.payload is .Array) or index >= .payload.items.count
        {
            fail SerializationError{"serialization array index is out of range"}
        }

        // `value` can be this array.
        var copy = value
        .payload.items[index] = #move copy
        .legacyArrayEncoding  = false
        .recomputeArrayKindState()
    }

    // Removes an array item and returns an owned copy of it.
    //
    // The remaining items keep their order. Fails when `index` is out of range.
    mtd removeItem(index: u64)->Value fail
        where ends .payload
    {
        if not (.payload is .Array) or index >= .payload.items.count
        {
            fail SerializationError{"serialization array index is out of range"}
        }

        let value = try .item(index)
        .legacyArrayEncoding = false
        .recomputeArrayKindState(removed: index)
        .payload.items.removeAtOrdered(index)
        return value
    }

    // Returns an owned copy of a map key and value at `index`.
    mtd const entry(index: u64)->struct {key: Value, value: Value} fail
    {
        if not (.payload is .Map) or index >= .payload.entries.count
        {
            fail SerializationError{"serialization map index is out of range"}
        }

        let item = .payload.entries[index]
        return {key: item.key, value: item.value}
    }

    // Appends owned key and value copies. [[Core.Serialization.TagBin]] orders keys by their canonical
    // wire bytes; duplicate encoded keys fail when the map is serialized.
    mtd addEntry(key, value: Value) fail
        where ends .payload
    {
        if not (.payload is .Map)
        {
            fail SerializationError{"serialization value is not a map"}
        }

        .payload.entries.add({key: key, value: value})
    }

    internal mtd addEntryMove(key, value: #move Value) fail
        where ends .payload
    {
        if not (.payload is .Map)
        {
            fail SerializationError{"serialization value is not a map"}
        }

        .payload.entries.add(ValueMapEntry{key: #move key, value: #move value})
    }

    // Replaces a map entry with owned copies of `key` and `value`.
    mtd setEntry(index: u64, key, value: Value) fail
        where ends .payload
    {
        if not (.payload is .Map) or index >= .payload.entries.count
        {
            fail SerializationError{"serialization map index is out of range"}
        }

        .payload.entries[index] = {key: key, value: value}
    }

    // Removes a map entry and returns owned copies of its key and value.
    //
    // The remaining entries keep their order. Fails when `index` is out of range.
    mtd removeEntry(index: u64)->struct {key: Value, value: Value} fail
        where ends .payload
    {
        if not (.payload is .Map) or index >= .payload.entries.count
        {
            fail SerializationError{"serialization map index is out of range"}
        }

        let item = .payload.entries[index]
        .payload.entries.removeAtOrdered(index)
        return {key: item.key, value: item.value}
    }

    // Returns the stable type ID of a typed record or extension.
    mtd const getTypeId()->Guid128 fail
    {
        switch .payload
        {
        case .Record:    return .payload.record.typeId
        case .Extension: return .payload.extension.typeId
        default:         fail SerializationError{"serialization value has no type ID"}
        }
    }

    // Returns the schema version of a typed record or extension.
    mtd const getSchemaVersion()->u32 fail
    {
        switch .payload
        {
        case .Record:    return .payload.record.schemaVersion
        case .Extension: return .payload.extension.schemaVersion
        default:         fail SerializationError{"serialization value has no schema version"}
        }
    }

    // Returns a record field ID and an owned value copy at `index`.
    mtd const field(index: u64)->struct {id: u32, value: Value} fail
    {
        if not (.payload is .Record) or index >= .payload.record.fields.count
        {
            fail SerializationError{"serialization record field index is out of range"}
        }

        let item = .payload.record.fields[index]
        return {id: item.id, value: item.value}
    }

    // Returns the fields of a record that can take a new field `id`.
    private mtd fieldsForNew(id: u32)->*Array!{ValueField} fail
        where result from .payload
    {
        if not (.payload is .Record)
        {
            fail SerializationError{"serialization value is not a record"}
        }

        if not id
        {
            fail SerializationError{"serialization record field ID cannot be zero"}
        }

        if .hasField(id)
        {
            fail SerializationError{"serialization record already contains this field ID"}
        }

        return ref .payload.record.fields
    }

    // Adds a field with a stable, nonzero 32-bit ID to this record.
    mtd addField(id: u32, value: Value) fail
        where ends .payload
    {
        let fields = try .fieldsForNew(id)
        fields.add({id: id, value: value})
    }

    internal mtd addFieldMove(id: u32, value: #move Value) fail
        where ends .payload
    {
        let fields = try .fieldsForNew(id)
        fields.add(ValueField{id: id, value: #move value})
    }

    // Appends a canonically ordered field without rescanning the record. Decoders use this
    // after they have validated strictly increasing IDs on the wire.
    internal mtd appendSortedFieldMove(id: u32, value: #move Value) fail
        where ends .payload
    {
        if not (.payload is .Record)
        {
            fail SerializationError{"serialization value is not a record"}
        }

        if not id or (.payload.record.fields.count and .payload.record.fields[.payload.record.fields.count - 1].id >= id)
        {
            fail SerializationError{"serialization record field IDs must be nonzero and increasing"}
        }

        .payload.record.fields.add(ValueField{id: id, value: #move value})
    }

    // Replaces a record field with an owned copy of `value`, or adds it when absent.
    mtd setField(id: u32, value: Value) fail
        where ends .payload
    {
        if not (.payload is .Record)
        {
            fail SerializationError{"serialization value is not a record"}
        }

        if not id
        {
            fail SerializationError{"serialization record field ID cannot be zero"}
        }

        let index = fieldIndex(.payload.record.fields.toSlice(), id)
        if index == Swag.U64.Max
        {
            .payload.record.fields.add({id: id, value: value})
        }
        else
        {
            // `value` can be this record, so it is copied before the field changes.
            .payload.record.fields[index] = {id: id, value: value}
        }
    }

    // Removes field `id` and reports whether a field was present.
    mtd removeField(id: u32)->bool fail
        where ends .payload
    {
        if not (.payload is .Record)
        {
            fail SerializationError{"serialization value is not a record"}
        }

        let index = fieldIndex(.payload.record.fields.toSlice(), id)
        if index == Swag.U64.Max
        {
            return false
        }

        .payload.record.fields.removeAtOrdered(index)
        return true
    }

    // Returns whether this record contains field `id`.
    mtd const hasField(id: u32)->bool => .findField(id) != null

    // Returns a borrowed pointer to record field `id`, or null when it is absent.
    //
    // The pointer is invalidated when this record is changed.
    mtd const findField(id: u32)->maybe *const Value
        where result from me
    {
        if not (.payload is .Record)
        {
            return null
        }

        let index = fieldIndex(.payload.record.fields.toSlice(), id)
        return index == Swag.U64.Max ? null : ref .payload.record.fields[index].value
    }

    // Records an unchanged array's legacy kind-9 encoding.
    internal mtd const hasLegacyArrayEncoding()->bool
    {
        return Swag.kindOf(.payload) == .Array and .legacyArrayEncoding
    }

    // Returns the common item kind, or null's kind for empty or mixed arrays.
    internal mtd const packedArrayItemKind()->ValueKind
    {
        return .arrayKindState == .Same ? .arrayItemKind : .Null
    }

    // Marks a freshly decoded array that used the legacy kind-9 encoding.
    internal mtd markLegacyArrayEncoding()
    {
        .legacyArrayEncoding = true
    }

    // Returns this opaque extension's owned payload bytes.
    mtd const extensionPayload()->Array!{u8} fail
    {
        if not (.payload is .Extension)
        {
            fail SerializationError{"serialization value is not an extension"}
        }

        return .payload.extension.bytes
    }

    // Returns the wire kind of this opaque value.
    mtd const getOpaqueKind()->u8 fail
    {
        if not (.payload is .Opaque)
        {
            fail SerializationError{"serialization value is not opaque"}
        }

        return .payload.opaque.kind
    }

    // Returns this opaque value's owned payload bytes.
    mtd const opaquePayload()->Array!{u8} fail
    {
        if not (.payload is .Opaque)
        {
            fail SerializationError{"serialization value is not opaque"}
        }

        return .payload.opaque.bytes
    }
}
