#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Reflection

using Swag

// Returns whether a reflected name is present and not empty.
#[ConstExpr]
private func isNamed(name: maybe string)->bool => name != null and name != ""

// Returns whether two reflected attribute types identify the same declaration.
#[ConstExpr]
private func sameAttributeType(left: maybe typeinfo, right: maybe typeinfo)->bool
{
    if left == null or right == null
    {
        return false
    }

    if isNamed(left.fullname) and isNamed(right.fullname)
    {
        return left.fullname == right.fullname
    }

    return isNamed(left.name) and left.name == right.name
}

// Returns the parameter named `value` of the `attribute` attached to a reflected field or value, or null.
//
// Returns null when `type` is null, does not carry `attribute`, or the attribute has no such parameter.
#[ConstExpr]
func attributeValue(type: maybe *const Swag.TypeValue, attribute: maybe typeinfo, value: maybe string)->maybe any
    where result from type
{
    return attributeValue(Reflection.attribute(type, attribute), value)
}

// Returns the parameter named `value` of the `attribute` attached to a reflected field or value, or `defaultValue`.
//
// The parameter is read as a `T`; the caller guarantees that `T` matches its declared type.
#[ConstExpr]
func attributeValue!{T}(type: maybe *const Swag.TypeValue, attribute: maybe typeinfo, value: maybe string, defaultValue: T)->T
{
    let found = attributeValue(type, attribute, value)
    return found == null ? defaultValue : assume cast(T, found)
}

// Returns the parameter named `value` of the `attribute` attached to a function, struct, or enum type, or null.
#[ConstExpr]
func attributeValue(type: maybe typeinfo, attribute: maybe typeinfo, value: maybe string)->maybe any
    where result from nothing
{
    return attributeValue(Reflection.attribute(type, attribute), value)
}

// Returns the parameter named `value` of a reflected attribute, or null.
#[ConstExpr]
func attributeValue(attribute: maybe *const Swag.Attribute, value: maybe string)->maybe any
    where result from attribute
{
    if not attribute
    {
        return null
    }

    for p in attribute.params where p.name == value
    {
        return p.value
    }

    return null
}

// Returns every instance of `attribute` attached to a reflected field or value.
#[ConstExpr]
func attributes(value: maybe *const Swag.TypeValue, attribute: maybe typeinfo)->Array!{*const Swag.Attribute}
    where result from value
{
    if not value
    {
        return {}
    }

    return attributesFromSlice(value.attributes, attribute)
}

// Returns every instance of `attribute` attached to a borrowed field.
#[ConstExpr]
func attributes(field: maybe *const Swag.TypeField, attribute: maybe typeinfo)->Array!{*const Swag.Attribute}
    where result from field
{
    if not field
    {
        return {}
    }

    return attributesFromSlice(field.attributes(), attribute)
}

#[ConstExpr]
private func attributesFromSlice(attributes: maybe [..] const Swag.Attribute, attribute: maybe typeinfo)->Array!{*const Swag.Attribute}
{
    var result: #returntype
    for ref it in attributes where sameAttributeType(attribute, it.type)
    {
        result.add(it)
    }

    return result
}

// Returns the first instance of `attribute` attached to a reflected field or value, or null.
#[ConstExpr]
func attribute(value: maybe *const Swag.TypeValue, attribute: maybe typeinfo)->maybe *const Swag.Attribute
    where result from value
{
    if not value
    {
        return null
    }

    return attributeFromSlice(value.attributes, attribute)
}

// Returns whether a reflected field or value carries `attribute`.
#[ConstExpr]
func hasAttribute(value: maybe *const Swag.TypeValue, attribute: maybe typeinfo)->bool => Reflection.attribute(value, attribute) != null

// Returns the first instance of `attribute` on a borrowed field, or null.
#[Swag.Inline, ConstExpr]
func attribute(field: maybe *const Swag.TypeField, attribute: maybe typeinfo)->maybe *const Swag.Attribute
    where result from field
{
    if not field
    {
        return null
    }

    return attributeFromSlice(field.attributes(), attribute)
}

// Returns the first matching attribute in the supplied slice, or null.
#[ConstExpr]
func attributeFromSlice(attributes: maybe [..] const Swag.Attribute, attribute: maybe typeinfo)->maybe *const Swag.Attribute
    where result from attributes
{
    for ref it in attributes where sameAttributeType(attribute, it.type)
    {
        return it
    }

    return null
}

// Returns whether a borrowed field carries `attribute`.
#[ConstExpr]
func hasAttribute(field: maybe *const Swag.TypeField, attribute: maybe typeinfo)->bool => Reflection.attribute(field, attribute) != null

// Returns the named parameter from the field's attribute, or null.
#[ConstExpr]
func attributeValue(field: maybe *const Swag.TypeField, attribute: maybe typeinfo, name: maybe string)->maybe any
    where result from field
{
    return attributeValue(Reflection.attribute(field, attribute), name)
}

// Returns the named parameter from the field's attribute, or `defaultValue`.
// The caller guarantees that `T` matches the declared parameter type.
#[ConstExpr]
func attributeValue!{T}(field: maybe *const Swag.TypeField, attribute: maybe typeinfo, name: maybe string, defaultValue: T)->T
    where result from field or defaultValue
{
    let found = attributeValue(field, attribute, name)
    return found == null ? defaultValue : assume cast(T, found)
}

// Returns every instance of `attribute` attached to `type`.
//
// Only function, struct, and enum types carry attributes; any other type returns an empty array.
#[ConstExpr]
func attributes(type: maybe typeinfo, attribute: maybe typeinfo)->Array!{*const Swag.Attribute}
    where result from nothing
{
    return attributesFromSlice(typeAttributes(type), attribute)
}

// Returns the first instance of `attribute` attached to `type`, or null.
//
// Only function, struct, and enum types carry attributes; any other type returns null.
#[ConstExpr]
func attribute(type: maybe typeinfo, attribute: maybe typeinfo)->maybe *const Swag.Attribute
    where result from nothing
{
    return attributeFromSlice(typeAttributes(type), attribute)
}

// Borrows the attributes attached to `type`, or returns null when its kind carries none.
#[ConstExpr]
private func typeAttributes(type: maybe typeinfo)->maybe [..] const Swag.Attribute
{
    if not type
    {
        return null
    }

    switch type.kind
    {
    case .Func:
        let typeFunc = assume cast(*const TypeInfoFunc, type)
        return typeFunc.attributes

    case .Struct:
        let typeStruct = assume cast(*const TypeInfoStruct, type)
        return typeStruct.attributes

    case .Enum:
        let typeEnum = assume cast(*const TypeInfoEnum, type)
        return typeEnum.attributes

    default:
        return null
    }
}

// Returns whether `type` carries `attribute`.
#[ConstExpr]
func hasAttribute(type: maybe typeinfo, attribute: maybe typeinfo)->bool => Reflection.attribute(type, attribute) != null
