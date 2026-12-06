#global public
#global namespace Serialization
#global namespace TagBin2

using Swag, Core.Errors

// Kind of value a fast-plan field holds. Every kind maps to exactly one wire node shape,
// so the writer and the reader both run a flat loop over the fields of a record.
#[Swag.NoDoc]
public enum FastKind: u8
{
    Bool
    S8
    S16
    S32
    S64
    U8
    U16
    U32
    U64
    F32
    F64
    Text
    Bytes
    PackedS8
    PackedS16
    PackedS32
    PackedS64
    PackedU16
    PackedU32
    PackedU64
    PackedU8
    PackedF32
    PackedF64
    PackedBool
    PackedText
    Record
    RecordArray
    BorrowedText
    ValueNode       // A tuple, converted through the generic `Value` rules.
}

// One serialized field of a fast record plan.
#[Swag.NoDoc]
public struct FastField
{
    id:        u32                    // Stable field identifier.
    offset:    u64                    // Byte offset of the field in the reflected struct.
    kind:      FastKind               // Wire shape of the field.
    record:    maybe *const FastRecord     // Nested record plan for `Record` and `RecordArray`.
    element:   maybe typeinfo              // Element type of an array field, `Bytes` and `RecordArray` included;
                                      // the tuple type of a `ValueNode` field.
    enumType:  maybe typeinfo              // Closed enum whose declared values the reader must enforce.
    fixedCount: u64                   // Element count of a static array field; zero for a dynamic array.
    zeroInit:  bool                   // A `RecordArray` element whose default value is all zero bytes.
    isRune:    bool                   // Values are runes and must be Unicode scalar values.
    nullable:  bool                   // A borrowed string field that may hold null.
    idBytes:   u64                    // Canonical varint of `id`, little-endian packed.
    idWidth:   u64                    // Width of `idBytes`.
    hintIndex: u64                    // First writer length-width hint owned by the field.
}

// Pre-resolved schema of a reflected record, with every nested type resolved too.
#[Swag.NoDoc]
public struct FastRecord
{
    structType: maybe *const Swag.TypeInfoStruct
    typeId:     Guid128
    version:    u32
    fields:     Array!{FastField}
    header:     Array!{u8}      // Nested-record prefix: type ID, version varint, field count varint.
    sidecarOffset: u64          // Byte offset of the unknown-field sidecar when `hasSidecar` is set.
    hasSidecar:    bool         // Whether the record retains unknown fields for lossless relay.
    usesValueNodes: bool        // Whether the record, or one below it, holds a `ValueNode` field.
    hintBase:   u64
    hintCount:  u64             // Number of hint slots in this record and below (root only).
    building:   bool
}

private
{
    var g_FastBuilding: Array!{u64}
    var g_FastPlans:    HashTable!{u64, *FastRecord}
    var g_FastPool:     ArrayPtr!{FastRecord}
    var g_FastRejected: HashTable!{u64, bool}
    var g_FastLock:     Swag.RWLock
    var g_FastEnabled:  bool = true
}

// Turns the fast typed path on or off for the whole process. Differential tests disable it to
// obtain the reference bytes and values from the general implementation.
#[Swag.NoDoc]
public func setFastPathEnabled(enabled: bool)
{
    g_FastEnabled = enabled
}

// Number of hint slots a field owns.
const FastHintStride = 3_u64

// Deepest record nesting the fast path accepts; deeper schemas use the general path.
const FastMaxDepth = 32_u64

private func fastIsPlainStruct(type: maybe typeinfo)->bool
{
    if not type or not Reflection.isStruct(type) or Reflection.isTuple(type)
    {
        return false
    }

    if type == Core.String or Reflection.dynamicArrayElementType(type)
    {
        return false
    }

    return Swag.makeInterface(null, type, Serialization.ISerialize) == null
}

// Returns the fast kind of a native or packed field type, or false when the field needs the
// general path.
private func fastScalarKind(type: maybe typeinfo, kind: *FastKind)->bool
{
    if not type or Reflection.isEnum(type) or type.flags & .Nullable
    {
        return false
    }

    if type.kind != .Native
    {
        return false
    }

    let native = assume cast(*const Swag.TypeInfoNative, type)
    switch native.nativeKind
    {
    case .Bool: deref kind = .Bool
    case .S8:   deref kind = .S8
    case .S16:  deref kind = .S16
    case .S32:  deref kind = .S32
    case .S64:  deref kind = .S64
    case .U8:   deref kind = .U8
    case .U16:  deref kind = .U16
    case .U32:  deref kind = .U32
    case .U64:  deref kind = .U64
    case .F32:  deref kind = .F32
    case .F64:  deref kind = .F64
    default:    return false
    }

    return true
}

private func fastPackedKind(type: maybe typeinfo, kind: *FastKind)->bool
{
    var scalar: FastKind
    if not fastScalarKind(type, ref scalar)
    {
        return false
    }

    switch scalar
    {
    case .Bool: deref kind = .PackedBool
    case .S8:  deref kind = .PackedS8
    case .S16: deref kind = .PackedS16
    case .S32: deref kind = .PackedS32
    case .S64: deref kind = .PackedS64
    case .U16: deref kind = .PackedU16
    case .U32: deref kind = .PackedU32
    case .U64: deref kind = .PackedU64
    case .F32: deref kind = .PackedF32
    case .F64: deref kind = .PackedF64
    default:   return false
    }

    return true
}

// Short names are almost always ASCII: scan them inline and leave the SIMD validator for the rest.
internal func fastIsValidText(bytes: [..] const u8)->bool
{
    if bytes.count > 64
    {
        return Utf8.isValid(bytes)
    }

    var accumulated = 0_u8
    for index in bytes.count
    {
        accumulated |= bytes.buffer[index]
    }

    return accumulated < 0x80 or Utf8.isValid(bytes)
}

private func fastAppendVarint(output: *Array!{u8}, value: u64)
{
    var current = value
    while current >= 0x80
    {
        output.add(cast(u8, (current & 0x7F) | 0x80))
        current >>= 7
    }

    output.add(cast(u8, current))
}

// Classifies the element type of an array field, dynamic or static.
private func fastArrayKind(element: typeinfo, field: *FastField, hintCursor: *u64)->bool fail
{
    field.element = element
    if Reflection.isEnum(element)
    {
        let underlying = Reflection.enumUnderlyingType(element)
        if underlying == #typeof(u8)
        {
            field.kind = .PackedU8
        }
        else if not fastPackedKind(underlying, ref field.kind) or
                field.kind == .PackedBool or field.kind == .PackedF32 or field.kind == .PackedF64
        {
            return false
        }

        if not Reflection.hasAttribute(element, Serialization.EnumFlags) and
           not Reflection.hasAttribute(element, Serialization.Incomplete)
        {
            field.enumType = element
        }

        return true
    }

    if element == #typeof(u8)
    {
        field.kind = .Bytes
        return true
    }

    if element == #typeof(rune)
    {
        field.kind   = .PackedU32
        field.isRune = true
        return true
    }

    if element == #typeof(Core.String)
    {
        field.kind = .PackedText
        return true
    }

    if fastPackedKind(element, ref field.kind)
    {
        return true
    }

    if fastIsPlainStruct(element)
    {
        field.kind     = .RecordArray
        field.zeroInit = fastHasZeroDefault(element)
        field.record   = try fastPlanForNested(assume cast(*const Swag.TypeInfoStruct, element), hintCursor)
        return field.record != null
    }

    return false
}

// Returns whether a new element of `type` starts as zero bytes, so that a reader can clear its
// slot instead of default-initializing it through reflection. A type without a default value is
// cleared too, and is fully written by the reader.
private func fastHasZeroDefault(type: typeinfo)->bool
{
    if not Reflection.canDefaultInit(type)
    {
        return true
    }

    var image: Array!{u8}
    image.resize(type.sizeof)
    if not image.count
    {
        return true
    }

    let bytes = unwrap image.buffer
    Memory.clear(bytes, image.count)
    Memory.defaultInit(bytes, type)
    for index in image.count
    {
        if bytes[index]
        {
            Memory.dropType(bytes, type)
            return false
        }
    }

    return true
}

// Classifies the type of a record field, or returns false when it needs the general path.
private func fastFieldKind(fieldType: typeinfo, field: *FastField, hintCursor: *u64)->bool fail
{
    if Reflection.isEnum(fieldType)
    {
        // An enum travels as its underlying integer; a closed enum rejects undeclared values.
        let underlying = Reflection.enumUnderlyingType(fieldType)
        if not fastScalarKind(underlying, ref field.kind) or
           field.kind == .Bool or field.kind == .F32 or field.kind == .F64
        {
            return false
        }

        if not Reflection.hasAttribute(fieldType, Serialization.EnumFlags) and
           not Reflection.hasAttribute(fieldType, Serialization.Incomplete)
        {
            field.enumType = fieldType
        }

        return true
    }

    if Reflection.isString(fieldType)
    {
        // A borrowed string decodes into a view of an owner kept in the unknown-field sidecar.
        field.kind     = .BorrowedText
        field.nullable = fieldType.flags & .Nullable != 0
        return true
    }

    if fieldType == #typeof(rune)
    {
        field.kind   = .U32
        field.isRune = true
        return true
    }

    if fastScalarKind(fieldType, ref field.kind)
    {
        return true
    }

    if Reflection.isStaticArray(fieldType)
    {
        let arrayType = assume cast(*const Swag.TypeInfoArray, fieldType)
        if not arrayType.count or arrayType.count > Serialization.TagBin2.MaxItems
        {
            return false
        }

        field.fixedCount = arrayType.count
        return try fastArrayKind(Reflection.resolveAliases(arrayType.pointedType), field, hintCursor)
    }

    if not Reflection.isStruct(fieldType)
    {
        return false
    }

    if fieldType == Core.String
    {
        field.kind = .Text
        return true
    }

    let elementType = Reflection.dynamicArrayElementType(fieldType)
    if elementType
    {
        return try fastArrayKind(Reflection.resolveAliases(elementType), field, hintCursor)
    }

    // A tuple keeps the generic `Value` rules for its own content; only that field takes the
    // slower conversion, and the rest of the record stays on the flat plan.
    if Reflection.isTuple(fieldType)
    {
        let tupleType = assume cast(*const Swag.TypeInfoStruct, fieldType)
        for item in tupleType.fields
        {
            if tagBin2IsBorrowedString(item.pointedType)
            {
                return false
            }
        }

        field.kind    = .ValueNode
        field.element = fieldType
        return true
    }

    if fastIsPlainStruct(fieldType)
    {
        field.kind   = .Record
        field.record = try fastPlanForNested(assume cast(*const Swag.TypeInfoStruct, fieldType), hintCursor)
        return field.record != null
    }

    return false
}

private func fastBuildRecord(type: *const Swag.TypeInfoStruct, record: *FastRecord, hintCursor: *u64)->bool fail
{
    // A record that contains itself has no bounded depth; leave it to the general path.
    let key = cast(u64, type)
    if g_FastBuilding.contains(key) or g_FastBuilding.count >= FastMaxDepth
    {
        return false
    }

    g_FastBuilding.add(key)
    defer discard g_FastBuilding.popBack()

    let plan = try Serialization.tagBin2PlanFor(type)
    if plan.hasISerialize
    {
        return false
    }

    record.structType    = type
    record.hasSidecar    = plan.hasUnknownFields
    record.sidecarOffset = plan.unknownFieldsOffset
    record.typeId     = plan.typeId
    record.version    = plan.version
    record.hintBase   = deref hintCursor
    deref hintCursor      += plan.fields.count * FastHintStride

    for ref planned in plan.fields
    {
        if planned.compressed
        {
            return false
        }

        var field: FastField
        field.id        = planned.id
        field.offset    = planned.value.offset
        field.hintIndex = record.hintBase + cast(u64, record.fields.count) * FastHintStride

        var encodedId: Array!{u8}
        fastAppendVarint(ref encodedId, planned.id)
        field.idWidth = encodedId.count
        for byte, index in encodedId
        {
            field.idBytes |= cast(u64, byte) << (index * 8)
        }

        if not planned.value.pointedType
        {
            return false
        }

        let fieldType = Reflection.resolveAliases(planned.value.pointedType)
        if not try fastFieldKind(fieldType, ref field, hintCursor)
        {
            return false
        }

        if field.kind == .ValueNode or
           ((field.kind == .Record or field.kind == .RecordArray) and (unwrap field.record).usesValueNodes)
        {
            record.usesValueNodes = true
        }

        record.fields.add(field)
    }

    // Nested record prefix: type ID and schema version. The field count follows it, because a
    // sidecar adds a per-value number of unknown fields.
    record.header.add(record.typeId.bytes)
    fastAppendVarint(ref record.header, record.version)
    return true
}

// Builds a nested plan without registering it, so nested plans stay owned by their root.
private func fastPlanForNested(type: *const Swag.TypeInfoStruct, hintCursor: *u64)->maybe *const FastRecord fail
{
    let nested = g_FastPool.addNew()
    nested.building = true
    if not try fastBuildRecord(type, nested, hintCursor)
    {
        return null
    }

    nested.building = false
    return nested
}

// Returns the cached fast plan of a root record, or null when the record, or anything it
// contains, needs the general path. Plans live for the whole process.
#[Swag.NoDoc]
public func fastPlanFor(type: *const Swag.TypeInfoStruct)->maybe *const FastRecord fail
{
    if not g_FastEnabled
    {
        return null
    }

    let key = cast(u64, type)
    scope
    {
        Sync.sharedLock(ref g_FastLock)
        let existing = g_FastPlans.tryFind(key)
        if existing
        {
            return existing.value
        }

        if g_FastRejected.tryFind(key)
        {
            return null
        }
    }

    Sync.scopedLock(ref g_FastLock)
    let existing = g_FastPlans.tryFind(key)
    if existing
    {
        return existing.value
    }

    if g_FastRejected.tryFind(key)
    {
        return null
    }

    let root = g_FastPool.addNew()
    var hintCursor = 0_u64
    let built = try fastBuildRecord(type, root, ref hintCursor)
    if not built
    {
        g_FastRejected.add(key, true)
        return null
    }

    root.hintCount = hintCursor
    g_FastPlans.add(key, root)
    return root
}
