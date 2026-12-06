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
    var result: #returntype
    if not value
    {
        return result
    }

    for ref it in value.attributes where sameAttributeType(attribute, it.type)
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

    for ref it in value.attributes where sameAttributeType(attribute, it.type)
    {
        return it
    }

    return null
}

// Returns whether a reflected field or value carries `attribute`.
#[ConstExpr]
func hasAttribute(value: maybe *const Swag.TypeValue, attribute: maybe typeinfo)->bool => Reflection.attribute(value, attribute) != null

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
