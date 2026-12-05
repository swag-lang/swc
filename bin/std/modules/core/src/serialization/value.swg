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

// Owns one typed value that can be nested in arrays, maps, records, or extensions.
//
// Factories establish the value kind and its payload. Collection methods copy their values,
// and accessors return owned copies; callers can update a nested value with `setItem`,
// `setEntry`, or `setField` without retaining a pointer into this value. This keeps edits
// explicit so a future wire reader can invalidate any preserved bytes for the changed value.
#[Swag.Opaque]
struct Value
{
    internal
    {
        kind:          ValueKind
        booleanValue:  bool
        signedValue:   s64
        unsignedValue: u64
        float32Value:  f32
        float64Value:  f64
        textValue:     String
        bytesValue:    Array!{u8}
        items:         Array!{Value}
        entries:       Array!{ValueMapEntry}
        fields:        Array!{ValueField}
        typeId:        Guid128
        schemaVersion: u32
        opaqueKind:    u8
        rawPayload:    Array!{u8}
        preservedWire: Array!{u8}
    }
}

public impl Value
{
    // Creates the null value.
    func nullValue()->Value
    {
        return {kind: .Null}
    }

    // Creates a boolean value.
    func fromBool(value: bool)->Value
    {
        return {kind: .Boolean, booleanValue: value}
    }

    // Creates a signed 64-bit integer value.
    func fromS64(value: s64)->Value
    {
        return {kind: .Signed, signedValue: value}
    }

    // Creates an unsigned 64-bit integer value.
    func fromU64(value: u64)->Value
    {
        return {kind: .Unsigned, unsignedValue: value}
    }

    // Creates an IEEE-754 binary32 value.
    func fromF32(value: f32)->Value
    {
        return {kind: .Float32, float32Value: value}
    }

    // Creates an IEEE-754 binary64 value.
    func fromF64(value: f64)->Value
    {
        return {kind: .Float64, float64Value: value}
    }

    // Creates a UTF-8 text value by copying the borrowed string.
    //
    // Fails when `value` is not valid UTF-8.
    func fromText(value: string)->Value fail
    {
        if not Utf8.isValid(cast(const [..] u8, value))
        {
            fail SerializationError{"serialization text is not valid UTF-8"}
        }

        return {kind: .Text, textValue: String.from(value)}
    }

    // Creates a byte string by copying the borrowed bytes.
    func fromBytes(value: const [..] u8)->Value
    {
        var result: #returntype
        result.kind = .Bytes
        result.bytesValue.add(value)
        return result
    }

    // Creates an empty array value.
    func array()->Value
    {
        return {kind: .Array}
    }

    // Creates an empty map value.
    func map()->Value
    {
        return {kind: .Map}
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

        return {kind: .Record, typeId: typeId, schemaVersion: schemaVersion}
    }

    // Creates an opaque extension value with owned payload bytes.
    //
    // Fails when `typeId` is the all-zero ID.
    func extension(typeId: Guid128, schemaVersion: u32, payload: const [..] u8)->Value fail
    {
        if typeId.isNull()
        {
            fail SerializationError{"serialization extension type ID cannot be null"}
        }

        var result: #returntype
        result.kind          = .Extension
        result.typeId        = typeId
        result.schemaVersion = schemaVersion
        result.rawPayload.add(payload)
        return result
    }

    // Creates an opaque future value kind with owned payload bytes.
    //
    // `kind` must be in the unassigned wire range 13 through 255. Values in the assigned
    // range use their corresponding factory instead.
    func opaque(kind: u8, payload: const [..] u8)->Value fail
    {
        if kind < 13
        {
            fail SerializationError{"opaque value kind is in the assigned wire range"}
        }

        var result: #returntype
        result.kind       = .Opaque
        result.opaqueKind = kind
        result.rawPayload.add(payload)
        return result
    }

    // Returns the kind of this value.
    mtd const valueKind()->ValueKind => .kind

    // Returns this value as a boolean or fails when it has another kind.
    mtd const asBool()->bool fail
    {
        if .kind != .Boolean
        {
            fail SerializationError{"serialization value is not a boolean"}
        }

        return .booleanValue
    }

    // Returns this value as a signed 64-bit integer or fails when it has another kind.
    mtd const asS64()->s64 fail
    {
        if .kind != .Signed
        {
            fail SerializationError{"serialization value is not a signed integer"}
        }

        return .signedValue
    }

    // Returns this value as an unsigned 64-bit integer or fails when it has another kind.
    mtd const asU64()->u64 fail
    {
        if .kind != .Unsigned
        {
            fail SerializationError{"serialization value is not an unsigned integer"}
        }

        return .unsignedValue
    }

    // Returns this value as an IEEE-754 binary32 value or fails when it has another kind.
    mtd const asF32()->f32 fail
    {
        if .kind != .Float32
        {
            fail SerializationError{"serialization value is not a binary32 number"}
        }

        return .float32Value
    }

    // Returns this value as an IEEE-754 binary64 value or fails when it has another kind.
    mtd const asF64()->f64 fail
    {
        if .kind != .Float64
        {
            fail SerializationError{"serialization value is not a binary64 number"}
        }

        return .float64Value
    }

    // Returns an owned copy of this value's UTF-8 text or fails when it has another kind.
    mtd const asText()->String fail
    {
        if .kind != .Text
        {
            fail SerializationError{"serialization value is not text"}
        }

        return .textValue
    }

    internal mtd const textBytes()->const [..] u8 fail
    {
        if .kind != .Text
        {
            fail SerializationError{"serialization value is not text"}
        }

        return cast(const [..] u8, .textValue)
    }

    // Returns an owned copy of this value's bytes or fails when it has another kind.
    mtd const asBytes()->Array!{u8} fail
    {
        if .kind != .Bytes
        {
            fail SerializationError{"serialization value is not a byte string"}
        }

        return .bytesValue
    }

    internal mtd const bytesView()->const [..] u8 fail
    {
        if .kind != .Bytes
        {
            fail SerializationError{"serialization value is not a byte string"}
        }

        return .bytesValue.toSlice()
    }

    // Returns the number of children in an array, map, or record.
    mtd const count()->u64
    {
        switch .kind
        {
        case .Array:  return .items.count
        case .Map:    return .entries.count
        case .Record: return .fields.count
        default:      return 0
        }
    }

    internal mtd const arrayItems()->const [..] Value fail
    {
        if .kind != .Array
        {
            fail SerializationError{"serialization value is not an array"}
        }

        return .items.toSlice()
    }

    internal mtd const mapEntries()->const [..] ValueMapEntry fail
    {
        if .kind != .Map
        {
            fail SerializationError{"serialization value is not a map"}
        }

        return .entries.toSlice()
    }

    internal mtd const recordFields()->const [..] ValueField fail
    {
        if .kind != .Record
        {
            fail SerializationError{"serialization value is not a record"}
        }

        return .fields.toSlice()
    }

    // Reserves storage for decoder-owned collection children without changing the value.
    internal mtd reserveArrayItems(capacity: u64) fail
    {
        if .kind != .Array
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .items.reserve(capacity)
    }

    internal mtd reserveMapEntries(capacity: u64) fail
    {
        if .kind != .Map
        {
            fail SerializationError{"serialization value is not a map"}
        }

        .entries.reserve(capacity)
    }

    internal mtd reserveRecordFields(capacity: u64) fail
    {
        if .kind != .Record
        {
            fail SerializationError{"serialization value is not a record"}
        }

        .fields.reserve(capacity)
    }

    // Returns an owned copy of an array item at `index`.
    mtd const item(index: u64)->Value fail
    {
        if .kind != .Array or index >= .items.count
        {
            fail SerializationError{"serialization array index is out of range"}
        }

        return .items[index]
    }

    // Appends an owned copy of `value` to this array.
    mtd append(value: Value) fail
    {
        if .kind != .Array
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .items.add(value)
        .preservedWire.clear()
    }

    // Appends scalar items in place, without a temporary value to move and drop. Decoders call
    // them on an array they created and reserved themselves.
    internal mtd appendBoolItem(value: bool)
    {
        let slot = .items.emplaceInitAddress()
        slot.kind         = .Boolean
        slot.booleanValue = value
    }

    internal mtd appendSignedItem(value: s64)
    {
        let slot = .items.emplaceInitAddress()
        slot.kind        = .Signed
        slot.signedValue = value
    }

    internal mtd appendUnsignedItem(value: u64)
    {
        let slot = .items.emplaceInitAddress()
        slot.kind          = .Unsigned
        slot.unsignedValue = value
    }

    internal mtd appendMove(value: #move Value) fail
    {
        if .kind != .Array
        {
            fail SerializationError{"serialization value is not an array"}
        }

        .items.add(#move value)
        .preservedWire.clear()
    }

    // Replaces an array item with an owned copy of `value`.
    mtd setItem(index: u64, value: Value) fail
    {
        if .kind != .Array or index >= .items.count
        {
            fail SerializationError{"serialization array index is out of range"}
        }

        .items[index] = value
        .preservedWire.clear()
    }

    // Removes an array item and returns an owned copy of it.
    //
    // The remaining items keep their order. Fails when `index` is out of range.
    mtd removeItem(index: u64)->Value fail
    {
        if .kind != .Array or index >= .items.count
        {
            fail SerializationError{"serialization array index is out of range"}
        }

        let value = .items[index]
        .items.removeAtOrdered(index)
        .preservedWire.clear()
        return value
    }

    // Returns an owned copy of a map key and value at `index`.
    mtd const entry(index: u64)->{key: Value, value: Value} fail
    {
        if .kind != .Map or index >= .entries.count
        {
            fail SerializationError{"serialization map index is out of range"}
        }

        let item = .entries[index]
        return {key: item.key, value: item.value}
    }

    // Appends an owned key and value pair to this map.
    mtd addEntry(key, value: Value) fail
    {
        if .kind != .Map
        {
            fail SerializationError{"serialization value is not a map"}
        }

        .entries.add({key: key, value: value})
        .preservedWire.clear()
    }

    internal mtd addEntryMove(key, value: #move Value) fail
    {
        if .kind != .Map
        {
            fail SerializationError{"serialization value is not a map"}
        }

        var entry = ValueMapEntry{key: #move key, value: #move value}
        .entries.add(#move entry)
        .preservedWire.clear()
    }

    // Replaces a map entry with owned copies of `key` and `value`.
    mtd setEntry(index: u64, key, value: Value) fail
    {
        if .kind != .Map or index >= .entries.count
        {
            fail SerializationError{"serialization map index is out of range"}
        }

        .entries[index] = {key: key, value: value}
        .preservedWire.clear()
    }

    // Removes a map entry and returns owned copies of its key and value.
    //
    // The remaining entries keep their order. Fails when `index` is out of range.
    mtd removeEntry(index: u64)->{key: Value, value: Value} fail
    {
        if .kind != .Map or index >= .entries.count
        {
            fail SerializationError{"serialization map index is out of range"}
        }

        let item = .entries[index]
        .entries.removeAtOrdered(index)
        .preservedWire.clear()
        return {key: item.key, value: item.value}
    }

    // Returns the stable type ID of a typed record or extension.
    mtd const getTypeId()->Guid128 fail
    {
        if .kind != .Record and .kind != .Extension
        {
            fail SerializationError{"serialization value has no type ID"}
        }

        return .typeId
    }

    // Returns the schema version of a typed record or extension.
    mtd const getSchemaVersion()->u32 fail
    {
        if .kind != .Record and .kind != .Extension
        {
            fail SerializationError{"serialization value has no schema version"}
        }

        return .schemaVersion
    }

    // Returns a record field ID and an owned value copy at `index`.
    mtd const field(index: u64)->{id: u32, value: Value} fail
    {
        if .kind != .Record or index >= .fields.count
        {
            fail SerializationError{"serialization record field index is out of range"}
        }

        let item = .fields[index]
        return {id: item.id, value: item.value}
    }

    // Adds a field with a stable, nonzero 32-bit ID to this record.
    mtd addField(id: u32, value: Value) fail
    {
        if .kind != .Record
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

        .fields.add({id: id, value: value})
        .preservedWire.clear()
    }

    internal mtd addFieldMove(id: u32, value: #move Value) fail
    {
        if .kind != .Record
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

        var field = ValueField{id: id, value: #move value}
        .fields.add(#move field)
        .preservedWire.clear()
    }

    // Appends a canonically ordered field without rescanning the record. Decoders use this
    // after they have validated strictly increasing IDs on the wire.
    internal mtd appendSortedFieldMove(id: u32, value: #move Value) fail
    {
        if .kind != .Record
        {
            fail SerializationError{"serialization value is not a record"}
        }

        if not id or (.fields.count and .fields[.fields.count - 1].id >= id)
        {
            fail SerializationError{"serialization record field IDs must be nonzero and increasing"}
        }

        var field = ValueField{id: id, value: #move value}
        .fields.add(#move field)
        .preservedWire.clear()
    }

    // Replaces a record field with an owned copy of `value`, or adds it when absent.
    mtd setField(id: u32, value: Value) fail
    {
        if .kind != .Record
        {
            fail SerializationError{"serialization value is not a record"}
        }

        if not id
        {
            fail SerializationError{"serialization record field ID cannot be zero"}
        }

        for &field in .fields
        {
            if field.id == id
            {
                field.value = value
                .preservedWire.clear()
                return
            }
        }

        .fields.add({id: id, value: value})
        .preservedWire.clear()
    }

    // Removes field `id` and reports whether a field was present.
    mtd removeField(id: u32)->bool fail
    {
        if .kind != .Record
        {
            fail SerializationError{"serialization value is not a record"}
        }

        for index in .fields.count
        {
            if .fields[index].id == id
            {
                .fields.removeAtOrdered(index)
                .preservedWire.clear()
                return true
            }
        }

        return false
    }

    // Returns whether this record contains field `id`.
    mtd const hasField(id: u32)->bool
    {
        if .kind != .Record
        {
            return false
        }

        for &field in .fields
        {
            if field.id == id
            {
                return true
            }
        }

        return false
    }

    // Returns a borrowed pointer to record field `id`, or null when it is absent.
    //
    // The pointer is invalidated when this record is changed.
    mtd const findField(id: u32)->const *Value?
    {
        if .kind != .Record
        {
            return null
        }

        for &field in .fields
        {
            if field.id == id
            {
                return &field.value
            }
        }

        return null
    }

    // Returns the complete original wire node when exact float bits need preservation.
    internal mtd const preservedWireBytes()->const [..] u8
    {
        return .preservedWire.toSlice()
    }

    internal mtd const hasPreservedWire()->bool
    {
        return not .preservedWire.isEmpty()
    }

    // Stores a validated complete TagBin v2 wire node on a freshly decoded value.
    internal mtd setPreservedWire(bytes: const [..] u8)
    {
        .preservedWire.clear()
        .preservedWire.add(bytes)
    }

    // Returns this opaque extension's owned payload bytes.
    mtd const extensionPayload()->Array!{u8} fail
    {
        if .kind != .Extension
        {
            fail SerializationError{"serialization value is not an extension"}
        }

        return .rawPayload
    }

    // Returns the wire kind of this opaque value.
    mtd const getOpaqueKind()->u8 fail
    {
        if .kind != .Opaque
        {
            fail SerializationError{"serialization value is not opaque"}
        }

        return .opaqueKind
    }

    // Returns this opaque value's owned payload bytes.
    mtd const opaquePayload()->Array!{u8} fail
    {
        if .kind != .Opaque
        {
            fail SerializationError{"serialization value is not opaque"}
        }

        return .rawPayload
    }
}
