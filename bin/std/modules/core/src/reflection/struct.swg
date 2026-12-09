#global public
#global namespace Reflection

using Swag

// Returns whether `type` is a struct whose name is `name`.
#[ConstExpr]
func isNamedStruct(type: maybe typeinfo, name: maybe string)->bool
{
    if not isStruct(type)
    {
        return false
    }

    let typeStruct = assume cast(*const TypeInfoStruct, type)
    return typeStruct.structName == name
}

// Returns the reflected method `name` of a struct type, or null when it does not exist.
#[ConstExpr]
func findMethod(type: maybe typeinfo, name: maybe string)->maybe *const TypeValue
{
    if not isStruct(type)
    {
        return null
    }

    let typeStruct = assume cast(*const TypeInfoStruct, type)
    for ref it in typeStruct.methods where it.name == name
    {
        return it
    }

    return null
}

// Returns the reflected field `name` of a struct type, or null when it does not exist.
#[ConstExpr]
func findField(type: maybe typeinfo, name: maybe string)->maybe *const TypeField
{
    if not isStruct(type)
    {
        return null
    }

    let typeStruct = assume cast(*const TypeInfoStruct, type)
    let fields     = typeStruct.fields

    // Wide records can reject most fields without resolving their name pointers.
    if fields.count >= 16 and name
    {
        let crc = Hash.Crc32.compute(name)
        for ref field in fields where field.crc == crc and field.hasName(name)
        {
            return field
        }

        return null
    }

    for ref field in fields where field.hasName(name)
    {
        return field
    }

    return null
}

// Returns the CRC of the field `name` of a struct type, or 0 when the field does not exist.
//
// The value is the `crc` the compiler exported in the field's [[Swag.TypeField]], so a caller
// can switch on `item.typeValue.crc` without recomputing the hash.
#[ConstExpr]
func fieldCrc(type: typeinfo, name: string)->u32 => findField(type, name)?.crc orelse 0

// Copies the value of `field` from the struct at `source` into `destination`.
//
// The copy follows [[Core.Reflection.assign]]. Nothing happens when a pointer or the field type is null.
#[ConstExpr]
func readFieldValue(destination: maybe *void, field: maybe *const TypeField, source: maybe *void)
{
    if not destination or not field or not source
    {
        return
    }

    let fieldType = field.pointedType()
    if not fieldType
    {
        return
    }

    Reflection.assign(destination, cast([*] u8, source) + field.offset, fieldType)
}

// Copies the field described by a standalone value from `source` to `destination`.
#[ConstExpr]
func readFieldValue(destination: maybe *void, field: maybe *const TypeValue, source: maybe *void)
{
    if destination and field and source and field.pointedType
    {
        Reflection.assign(destination, cast([*] u8, source) + field.offset, field.pointedType)
    }
}

// Copies the value at `source` into `field` of the struct at `destination`.
//
// The copy follows [[Core.Reflection.assign]]. Nothing happens when a pointer or the field type is null.
#[ConstExpr]
func writeFieldValue(destination: maybe *void, field: maybe *const TypeField, source: maybe *const void)
{
    if not destination or not field or not source
    {
        return
    }

    let fieldType = field.pointedType()
    if not fieldType
    {
        return
    }

    Reflection.assign(cast([*] u8, destination) + field.offset, source, fieldType)
}

// Copies `source` to the field described by a standalone value in `destination`.
#[ConstExpr]
func writeFieldValue(destination: maybe *void, field: maybe *const TypeValue, source: maybe *const void)
{
    if destination and field and source and field.pointedType
    {
        Reflection.assign(cast([*] u8, destination) + field.offset, source, field.pointedType)
    }
}

// Returns whether a struct type has the method `name`.
#[ConstExpr]
func hasMethod(type: maybe typeinfo, name: maybe string)->bool => findMethod(type, name) != null

// Returns whether values of `type` can use the default `<=>` comparison.
#[ConstExpr]
func canCompare(type: maybe typeinfo)->bool
{
    if not type
    {
        return false
    }

    switch type.kind
    {
    case .Alias:
        let typeAlias = assume cast(*const TypeInfoAlias, type)
        return canCompare(typeAlias.rawType)

    case .Enum:
        let typeEnum = assume cast(*const TypeInfoEnum, type)
        return canCompare(typeEnum.rawType)

    case .Pointer:
        return true

    case .Native:
        let typeNative = assume cast(*const TypeInfoNative, type)
        switch typeNative.nativeKind
        {
        case .S8, .S16, .S32, .S64, .U8, .U16, .U32, .U64, .F32, .F64, .Rune, .String: return true
        default: return false
        }

    case .Struct:
        return true

    default:
        return false
    }
}

#[ConstExpr, Inline]
{
    // Returns whether values of `type` must be dropped.
    func hasDrop(type: maybe typeinfo)->bool => type and (type.flags & TypeInfoFlags.HasDrop)

    // Returns whether values of `type` need a post-move hook after their bytes are relocated.
    func hasPostMove(type: maybe typeinfo)->bool => type and (type.flags & TypeInfoFlags.HasPostMove)

    // Returns whether values of `type` need a post-copy hook after their bytes are copied.
    func hasPostCopy(type: maybe typeinfo)->bool => type and (type.flags & TypeInfoFlags.HasPostCopy)

    // Returns whether values of `type` contain identity slots managed by [[Swag.DynCast]], in embedded fields and array elements included.
    //
    // Initialize new storage and use typed assignments when copying a view of such a value into a
    // new complete object.
    func hasDynamicStorage(type: maybe typeinfo)->bool => type and (type.flags & TypeInfoFlags.HasDynamicStorage)

    // Returns whether values of `type` can be copied.
    func canCopy(type: maybe typeinfo)->bool => type and (type.flags & TypeInfoFlags.CanCopy)

    // Returns whether values of `type` are plain data that can be copied and relocated as raw bytes.
    //
    // A plain-data type has no drop, post-move, or post-copy hook and no dynamic identity storage.
    func isPod(type: maybe typeinfo)->bool
    {
        if not type
        {
            return false
        }

        const NonPodFlags = TypeInfoFlags.HasDrop |
                            TypeInfoFlags.HasPostMove |
                            TypeInfoFlags.HasPostCopy |
                            TypeInfoFlags.HasDynamicStorage
        return not (type.flags & NonPodFlags)
    }
}

// Returns whether a struct type implements the interface `itf`.
#[ConstExpr]
func hasInterface(type: maybe typeinfo, itf: typeinfo)->bool
{
    if not isStruct(type)
    {
        return false
    }

    let typeStruct = assume cast(*const TypeInfoStruct, type)
    for it in typeStruct.interfaces
    {
        // Compare with the canonical crc so a '?'-qualified interface type matches the
        // bare interface registered in the implementation list (same identity, different
        // nullability qualifier). Fall back to the name for entries without a pointed type.
        if it.pointedType
        {
            if it.pointedType.crc == itf.crc
            {
                return true
            }
        }
        else if it.name == itf.fullname
        {
            return true
        }
    }

    return false
}
