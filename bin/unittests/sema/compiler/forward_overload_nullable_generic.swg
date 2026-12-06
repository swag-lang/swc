#global private
using Swag

func getValue(type: typeinfo, attribute: typeinfo, value: string)->maybe any
{
    let attrib = getAttr(type, attribute)
    if not attrib
    {
        return null
    }
    return getValue(attrib, value)
}

func getValue!{T}(type: typeinfo, attribute: typeinfo, value: string, def: T)->T
{
    return def
}

func getAttr(_: typeinfo, _: typeinfo)->maybe *const Swag.Attribute
{
    return null
}

func getValue(_: *const Swag.Attribute, _: string)->maybe any
{
    return null
}

func semaTest001()
{
    Swag.assert(getValue(s32, s32, "x") == null)
}
