#global public
#global namespace Reflection

using Swag

// Returns whether two reflected attribute types identify the same declaration.
#[ConstExpr]
private func sameAttributeType(left: maybe typeinfo, right: maybe typeinfo)->bool
{
    if left == null or right == null
    {
        return false
    }

    if left.fullname != null and
       right.fullname != null and
       left.fullname != "" and
       right.fullname != ""
    {
        return left.fullname == right.fullname
    }

    if left.name != null and right.name != null and left.name != "" and right.name != ""
    {
        return left.name == right.name
    }

    return false
}

// Returns the parameter named `value` of the `attribute` attached to a reflected field or value, or null.
//
// Returns null when `type` is null, does not carry `attribute`, or the attribute has no such parameter.
#[ConstExpr]
func attributeValue(type: maybe *const Swag.TypeValue, attribute: maybe typeinfo, value: maybe string)->maybe any
{
    let attrib = Reflection.attribute(type, attribute)
    if not attrib
    {
        return null
    }

    return attributeValue(attrib, value)
}

// Returns the parameter named `value` of the `attribute` attached to a reflected field or value, or `defaultValue`.
//
// The parameter is read as a `T`; the caller guarantees that `T` matches its declared type.
#[ConstExpr]
func attributeValue!{T}(type: maybe *const Swag.TypeValue, attribute: maybe typeinfo, value: maybe string, defaultValue: T)->T
{
    let attrib = Reflection.attribute(type, attribute)
    if not attrib
    {
        return defaultValue
    }

    let attribVal = attributeValue(attrib, value)
    if attribVal == null
    {
        return defaultValue
    }

    return assume cast (T, attribVal)
}

// Returns the parameter named `value` of the `attribute` attached to a function, struct, or enum type, or null.
#[ConstExpr]
func attributeValue(type: maybe typeinfo, attribute: maybe typeinfo, value: maybe string)->maybe any
{
    let attrib = Reflection.attribute(type, attribute)
    if not attrib
    {
        return null
    }

    return attributeValue(attrib, value)
}

// Returns the parameter named `value` of a reflected attribute, or null.
#[ConstExpr]
func attributeValue(attribute: maybe *const Swag.Attribute, value: maybe string)->maybe any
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
{
    if not field
    {
        return null
    }

    let attributes = field.attributes()
    if not attributes.count
    {
        return null
    }

    return attributeFromSlice(attributes, attribute)
}

// Returns the first matching attribute in the supplied slice, or null.
#[ConstExpr]
func attributeFromSlice(attributes: maybe [..] const Swag.Attribute, attribute: maybe typeinfo)->maybe *const Swag.Attribute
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
{
    return attributeValue(Reflection.attribute(field, attribute), name)
}

// Returns the named parameter from the field's attribute, or `defaultValue`.
// The caller guarantees that `T` matches the declared parameter type.
#[ConstExpr]
func attributeValue!{T}(field: maybe *const Swag.TypeField, attribute: maybe typeinfo, name: maybe string, defaultValue: T)->T
{
    let value = attributeValue(field, attribute, name)
    if value == null
    {
        return defaultValue
    }

    return assume cast(T, value)
}

// Returns every instance of `attribute` attached to `type`.
//
// Only function, struct, and enum types carry attributes; any other type returns an empty array.
#[ConstExpr]
func attributes(type: maybe typeinfo, attribute: maybe typeinfo)->Array!{*const Swag.Attribute}
{
    var result: #returntype
    if not type
    {
        return result
    }

    switch type.kind
    {
    case .Func:
        let typeFunc = assume cast(*const TypeInfoFunc, type)
        for ref it in typeFunc.attributes where sameAttributeType(attribute, it.type)
        {
            result.add(it)
        }

    case .Struct:
        let typeStruct = assume cast(*const TypeInfoStruct, type)
        for ref it in typeStruct.attributes where sameAttributeType(attribute, it.type)
        {
            result.add(it)
        }

    case .Enum:
        let typeEnum = assume cast(*const TypeInfoEnum, type)
        for ref it in typeEnum.attributes where sameAttributeType(attribute, it.type)
        {
            result.add(it)
        }

    default:
        break
    }

    return result
}

// Returns the first instance of `attribute` attached to `type`, or null.
//
// Only function, struct, and enum types carry attributes; any other type returns null.
#[ConstExpr]
func attribute(type: maybe typeinfo, attribute: maybe typeinfo)->maybe *const Swag.Attribute
{
    if not type
    {
        return null
    }

    switch type.kind
    {
    case .Func:
        let typeFunc = assume cast(*const TypeInfoFunc, type)
        for ref it in typeFunc.attributes where sameAttributeType(attribute, it.type)
        {
            return it
        }

    case .Struct:
        let typeStruct = assume cast(*const TypeInfoStruct, type)
        for ref it in typeStruct.attributes where sameAttributeType(attribute, it.type)
        {
            return it
        }

    case .Enum:
        let typeEnum = assume cast(*const TypeInfoEnum, type)
        for ref it in typeEnum.attributes where sameAttributeType(attribute, it.type)
        {
            return it
        }

    default:
        break
    }

    return null
}

// Returns whether `type` carries `attribute`.
#[ConstExpr]
func hasAttribute(type: maybe typeinfo, attribute: maybe typeinfo)->bool => Reflection.attribute(type, attribute) != null
